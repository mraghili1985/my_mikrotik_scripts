<#
.SYNOPSIS
  Adds the IKEv2 VPN connection on a Windows client.

.EXAMPLE
  .\client-windows.ps1 -Server vpn1.example.com
  Then connect from Settings > Network > VPN and enter the panel username and password.
#>
param(
    [Parameter(Mandatory)] [string] $Server,
    [string] $Name = $Server
)

$ErrorActionPreference = 'Stop'

if (Get-VpnConnection -Name $Name -ErrorAction SilentlyContinue) {
    Remove-VpnConnection -Name $Name -Force
}

Add-VpnConnection -Name $Name -ServerAddress $Server -TunnelType Ikev2 `
    -AuthenticationMethod Eap -EncryptionLevel Required -RememberCredential -Force

# Strong settings that match the server (SHA256 / AES-256 / DH group 14).
# Without this, Windows uses SHA1 + modp1024, which the server also accepts.
Set-VpnConnectionIPsecConfiguration -ConnectionName $Name `
    -AuthenticationTransformConstants SHA256128 -CipherTransformConstants AES256 `
    -EncryptionMethod AES256 -IntegrityCheckMethod SHA256 -DHGroup Group14 -PfsGroup None -Force

Write-Host "VPN '$Name' added. Connect it and enter your username and password." -ForegroundColor Green
