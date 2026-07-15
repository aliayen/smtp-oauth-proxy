<#
.SYNOPSIS
    Restricts smtp-oauth-proxy's Entra ID app registration so it can send
    as ONLY one M365 mailbox (default: smtp@example.com).

.DESCRIPTION
    Before running this script:
      1. Create an app registration in the Entra ID portal (portal.azure.com >
         Microsoft Entra ID > App registrations).
      2. Add API permissions > Add a permission > Microsoft Graph >
         Application permissions > Mail.Send.
      3. Click "Grant admin consent for <tenant>" (requires Global/Application
         Administrator).
      4. Generate a secret under Certificates & secrets > New client secret,
         COPY THE VALUE IMMEDIATELY (it's never shown again).
      5. Write the app's "Application (client) ID" into the $AppId parameter
         below.

    Mail.Send (application) permission grants send access to EVERY mailbox
    in the tenant by default. This script creates an "Application Access
    Policy" in Exchange Online that restricts this app to $SenderMailbox
    only. Skipping this step means anyone who compromises the app can send
    email as any user in the tenant -- this is not optional.

.NOTES
    - If ExchangeOnlineManagement isn't installed on this machine, the
      script downloads it into $ModulePath (no admin rights required).
    - Connect-ExchangeOnline opens an interactive browser sign-in, so you
      must run this script in an interactive PowerShell session (the agent
      managing this repo cannot run it on your behalf).
    - Application Access Policy changes in Exchange Online can take up to
      ~30 minutes to propagate; if you see "Denied" immediately, wait a few
      minutes and re-run Test-ApplicationAccessPolicy.
    - If "type initializer for 'Microsoft.Identity.Client.NativeInterop.API'
      threw an exception" doesn't go away with -DisableWAM, the real cause
      usually isn't WAM itself: MSAL's native msalruntime.dll fails to load
      when the module path contains non-ASCII characters (e.g. accented
      letters) (see AzureAD/microsoft-authentication-library-for-dotnet#5430).
      If your default module path runs through a OneDrive-synced
      "Documents" folder whose name contains such a character, installation
      won't work there. That's why this script installs/imports
      ExchangeOnlineManagement from $ModulePath by default (fully ASCII,
      outside OneDrive) -- $env:LOCALAPPDATA generally isn't synced by
      OneDrive, and this path is safe as long as your username is ASCII.
    - IMPORTANT: if you already hit this error running Connect-ExchangeOnline
      in the SAME PowerShell window, the broken native assembly may already
      be loaded into that process, and .NET assemblies can't be unloaded
      within a process -- CLOSE that window and open a NEW one before
      running this script.
#>

param(
    # From Entra ID > App registrations > (your app) > Overview:
    # "Application (client) ID"
    [Parameter(Mandatory = $true)]
    [string]$AppId,

    # The ONLY mailbox the proxy will be allowed to send as
    [string]$SenderMailbox = "smtp@example.com",

    # Mail-enabled security group targeted by the Application Access Policy
    [string]$GroupName = "Graph-Relay-Allowed-Senders",

    # Admin account to connect to Exchange Online with (requires Exchange
    # Administrator or Global Administrator role)
    [Parameter(Mandatory = $true)]
    [string]$AdminUpn,

    # Disables the WAM (Web Account Manager) broker. Usually not needed
    # (see the $ModulePath note below) but left on by default as an extra
    # safeguard.
    [switch]$DisableWAM = $true,

    # Folder where ExchangeOnlineManagement will be installed/imported
    # from. Must not contain non-ASCII characters and must NOT be synced
    # by OneDrive -- otherwise you may hit a known .NET/MSAL bug where the
    # native msalruntime.dll fails to load
    # (AzureAD/microsoft-authentication-library-for-dotnet#5430), or run
    # into OneDrive's "cloud-only" placeholder files.
    [string]$ModulePath = (Join-Path $env:LOCALAPPDATA "smtp-oauth-proxy\PSModules")
)

$ErrorActionPreference = "Stop"

Write-Host "1) Checking for ExchangeOnlineManagement (path: $ModulePath)..." -ForegroundColor Cyan

if ($ModulePath -match '[^\x00-\x7F]') {
    Write-Warning "ModulePath contains non-ASCII characters, which may trigger the exact issue this script tries to avoid: $ModulePath"
}

$alreadyLoaded = Get-Module -Name ExchangeOnlineManagement -ErrorAction SilentlyContinue
if ($alreadyLoaded) {
    Write-Warning "ExchangeOnlineManagement is already loaded in this PowerShell session ($($alreadyLoaded.ModuleBase)). .NET assemblies can't be reloaded from a different path within a process -- if you hit the same error again, CLOSE THIS WINDOW and open a new PowerShell window."
}

New-Item -ItemType Directory -Force -Path $ModulePath | Out-Null
$installedManifest = Get-ChildItem -Path $ModulePath -Filter "ExchangeOnlineManagement.psd1" -Recurse -ErrorAction SilentlyContinue |
    Sort-Object FullName -Descending | Select-Object -First 1

if (-not $installedManifest) {
    Write-Host "   Module not found under $ModulePath, downloading..." -ForegroundColor Yellow
    Save-Module -Name ExchangeOnlineManagement -Path $ModulePath -Force
    $installedManifest = Get-ChildItem -Path $ModulePath -Filter "ExchangeOnlineManagement.psd1" -Recurse |
        Sort-Object FullName -Descending | Select-Object -First 1
}
else {
    Write-Host "   Module already present under $ModulePath." -ForegroundColor Green
}

Import-Module $installedManifest.FullName -Force

Write-Host "2) Connecting to Exchange Online ($AdminUpn) -- a browser sign-in window will open..." -ForegroundColor Cyan
if ($DisableWAM) {
    Connect-ExchangeOnline -UserPrincipalName $AdminUpn -DisableWAM
}
else {
    Connect-ExchangeOnline -UserPrincipalName $AdminUpn
}

try {
    Write-Host "3) Checking whether $SenderMailbox exists..." -ForegroundColor Cyan
    $mailbox = Get-Mailbox -Identity $SenderMailbox -ErrorAction SilentlyContinue
    if (-not $mailbox) {
        Write-Warning "No mailbox found for $SenderMailbox. Before continuing, create a Shared Mailbox for this address in the Exchange admin center (or M365 admin center) -- no license required."
        return
    }
    Write-Host "   Found: $($mailbox.PrimarySmtpAddress) ($($mailbox.RecipientTypeDetails))" -ForegroundColor Green

    Write-Host "4) Checking/creating mail-enabled security group: $GroupName..." -ForegroundColor Cyan
    $group = Get-DistributionGroup -Identity $GroupName -ErrorAction SilentlyContinue
    if (-not $group) {
        $group = New-DistributionGroup -Name $GroupName -Type "Security" -Members $SenderMailbox
        Write-Host "   Group created: $($group.PrimarySmtpAddress)" -ForegroundColor Green
    }
    else {
        Write-Host "   Group already exists: $($group.PrimarySmtpAddress)" -ForegroundColor Green
        $members = Get-DistributionGroupMember -Identity $GroupName | Select-Object -ExpandProperty PrimarySmtpAddress
        if ($members -notcontains $mailbox.PrimarySmtpAddress) {
            Add-DistributionGroupMember -Identity $GroupName -Member $SenderMailbox
            Write-Host "   $SenderMailbox added to the group." -ForegroundColor Green
        }
    }

    Write-Host "5) Creating/updating the Application Access Policy..." -ForegroundColor Cyan
    $existingPolicy = Get-ApplicationAccessPolicy | Where-Object { $_.AppId -eq $AppId }
    if ($existingPolicy) {
        Write-Host "   A policy already exists for $AppId, skipping. Check it manually: Get-ApplicationAccessPolicy" -ForegroundColor Yellow
    }
    else {
        New-ApplicationAccessPolicy `
            -AppId $AppId `
            -PolicyScopeGroupId $group.PrimarySmtpAddress `
            -AccessRight RestrictAccess `
            -Description "smtp-oauth-proxy: only allow sending as $SenderMailbox"
        Write-Host "   Policy created." -ForegroundColor Green
    }

    Write-Host "6) Running verification checks (if you see 'Denied' on the first attempt due to propagation delay, try again in a few minutes)..." -ForegroundColor Cyan
    Write-Host "   -- Expected to be granted ($SenderMailbox):" -ForegroundColor Cyan
    Test-ApplicationAccessPolicy -AppId $AppId -Identity $SenderMailbox

    Write-Host "   -- Expected to be denied (some other random user):" -ForegroundColor Cyan
    $otherMailbox = Get-Mailbox -ResultSize 5 | Where-Object { $_.PrimarySmtpAddress -ne $mailbox.PrimarySmtpAddress } | Select-Object -First 1
    if ($otherMailbox) {
        Test-ApplicationAccessPolicy -AppId $AppId -Identity $otherMailbox.PrimarySmtpAddress
    }
    else {
        Write-Host "   No other mailbox found to compare against, skipping this step." -ForegroundColor Yellow
    }
}
finally {
    Disconnect-ExchangeOnline -Confirm:$false
}
