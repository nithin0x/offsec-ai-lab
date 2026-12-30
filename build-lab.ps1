<#
.SYNOPSIS
    Configure a Windows lab host with the same bootstrap as Terraform user_data.

.DESCRIPTION
    Standalone host configuration for Uncensored AI for Offensive Security.
    Use on an existing Windows machine (local VM, bare metal, or EC2 you set up
    yourself) when you do not need the full AWS Terraform deploy, or to re-run
    bootstrap steps manually.

    Phases:
    1. Set Administrator + local admin user passwords
    2. Windows Firewall: RDP (3389), SSH (22), TCP 8080
    3. Install and configure OpenSSH Server
    4. Optional computer rename

    Tested on Windows Server 2025. Requires Run as Administrator.

.PARAMETER AdminUserName
    Local admin user to create or update (default: Admin).

.PARAMETER AdminPassword
    Password for Administrator and the local admin user (required).

.PARAMETER WindowsHostname
    Target computer name (NetBIOS limit 15 characters). Skipped when -SkipRename is set.

.PARAMETER LogPath
    Transcript log path on the host.

.PARAMETER SkipRename
    Do not rename the computer.

.EXAMPLE
    .\build-lab.ps1 -AdminPassword 'YourSecurePassword!'

.EXAMPLE
    .\build-lab.ps1 -AdminPassword 'YourSecurePassword!' -SkipRename

.EXAMPLE
    .\build-lab.ps1 -AdminUserName Admin -AdminPassword 'YourSecurePassword!' -WindowsHostname UAI-OffSec
#>
[CmdletBinding()]
param(
    [string]$AdminUserName = 'Admin',

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$AdminPassword,

    [string]$WindowsHostname = 'UAI-OffSec',
    [string]$LogPath = 'C:\Windows\Temp\build-lab.log',
    [switch]$SkipRename
)

$ErrorActionPreference = 'Stop'

function Assert-Administrator {
    $principal = New-Object Security.Principal.WindowsPrincipal(
        [Security.Principal.WindowsIdentity]::GetCurrent()
    )
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this script in an elevated PowerShell session (Run as Administrator).'
    }
}

function Set-SshFirewallRules {
    Write-Output 'Configuring Windows Firewall for SSH (TCP 22) on all profiles...'
    Set-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -Enabled True -Action Allow `
        -Profile Domain, Private, Public -ErrorAction SilentlyContinue
    if (-not (Get-NetFirewallRule -Name 'Terraform-Inbound-SSH-22' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'Terraform-Inbound-SSH-22' -DisplayName 'Terraform inbound SSH' `
            -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -Enabled True `
            -Profile Domain, Private, Public -ErrorAction SilentlyContinue
    }
    else {
        Set-NetFirewallRule -Name 'Terraform-Inbound-SSH-22' -Enabled True -Action Allow `
            -Profile Domain, Private, Public -ErrorAction SilentlyContinue
    }
}

function Set-RdpFirewallRules {
    Write-Output 'Configuring Windows Firewall for RDP (TCP 3389) on all profiles...'
    Get-NetFirewallRule -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayGroup -eq 'Remote Desktop' -and $_.Direction -eq 'Inbound' } |
        Enable-NetFirewallRule
    if (-not (Get-NetFirewallRule -Name 'Terraform-Inbound-RDP-3389' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'Terraform-Inbound-RDP-3389' `
            -DisplayName 'Terraform inbound RDP' `
            -Direction Inbound -Protocol TCP -LocalPort 3389 `
            -Action Allow -Enabled True `
            -Profile @('Domain', 'Private', 'Public')
    }
    else {
        Set-NetFirewallRule -Name 'Terraform-Inbound-RDP-3389' -Enabled True -Action Allow `
            -Profile Domain, Private, Public -ErrorAction SilentlyContinue
    }
}

function Set-AppFirewallRules {
    Write-Output 'Configuring Windows Firewall for application traffic (TCP 8080) on all profiles...'
    if (-not (Get-NetFirewallRule -Name 'Terraform-Inbound-TCP-8080' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'Terraform-Inbound-TCP-8080' -DisplayName 'Terraform inbound TCP 8080' `
            -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow -Enabled True `
            -Profile Domain, Private, Public -ErrorAction SilentlyContinue
    }
    else {
        Set-NetFirewallRule -Name 'Terraform-Inbound-TCP-8080' -Enabled True -Action Allow `
            -Profile Domain, Private, Public -ErrorAction SilentlyContinue
    }
}

function Confirm-RdpFirewallRules {
    $rule = Get-NetFirewallRule -Name 'Terraform-Inbound-RDP-3389' -ErrorAction Stop
    if ($rule.Enabled -ne 'True') {
        throw 'Terraform-Inbound-RDP-3389 exists but is not enabled.'
    }
    $portOk = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule |
        Where-Object { $_.Protocol -eq 'TCP' -and $_.LocalPort -eq 3389 }
    if (-not $portOk) {
        throw 'Terraform-Inbound-RDP-3389 is not configured for TCP port 3389.'
    }
    Write-Output 'CONFIRMED: Terraform-Inbound-RDP-3389 allows inbound TCP 3389 on all profiles.'
}

function Confirm-SshFirewallRules {
    $rule = Get-NetFirewallRule -Name 'Terraform-Inbound-SSH-22' -ErrorAction Stop
    if ($rule.Enabled -ne 'True') {
        throw 'Terraform-Inbound-SSH-22 exists but is not enabled.'
    }
    $portOk = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule |
        Where-Object { $_.Protocol -eq 'TCP' -and $_.LocalPort -eq 22 }
    if (-not $portOk) {
        throw 'Terraform-Inbound-SSH-22 is not configured for TCP port 22.'
    }
    Write-Output 'CONFIRMED: Terraform-Inbound-SSH-22 allows inbound TCP 22 on all profiles.'
}

function Confirm-AppFirewallRules {
    $rule = Get-NetFirewallRule -Name 'Terraform-Inbound-TCP-8080' -ErrorAction Stop
    if ($rule.Enabled -ne 'True') {
        throw 'Terraform-Inbound-TCP-8080 exists but is not enabled.'
    }
    $portOk = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule |
        Where-Object { $_.Protocol -eq 'TCP' -and $_.LocalPort -eq 8080 }
    if (-not $portOk) {
        throw 'Terraform-Inbound-TCP-8080 is not configured for TCP port 8080.'
    }
    Write-Output 'CONFIRMED: Terraform-Inbound-TCP-8080 allows inbound TCP 8080 on all profiles.'
}

function Confirm-LocalAccountsConfigured {
    param([string]$UserName)
    $admin = Get-LocalUser -Name 'Administrator' -ErrorAction Stop
    if (-not $admin.Enabled) {
        throw 'Administrator account is not enabled after password setup.'
    }
    $lab = Get-LocalUser -Name $UserName -ErrorAction Stop
    if (-not $lab.Enabled) {
        throw "User '$UserName' is not enabled after password setup."
    }
    if (-not (Get-LocalGroupMember -Group 'Administrators' -Member $UserName -ErrorAction SilentlyContinue)) {
        throw "User '$UserName' is not in the Administrators group."
    }
    Write-Output "CONFIRMED: local accounts Administrator and $UserName are enabled; $UserName is in Administrators."
}

function Install-OpenSshServer {
    Write-Output '=== Installing and configuring OpenSSH Server ==='
    $sshCapability = Get-WindowsCapability -Online |
        Where-Object { $_.Name -like 'OpenSSH.Server*' } |
        Select-Object -First 1
    if (-not $sshCapability) {
        throw 'OpenSSH.Server capability not found on this Windows image.'
    }
    if ($sshCapability.State -ne 'Installed') {
        Add-WindowsCapability -Online -Name $sshCapability.Name
    }

    Set-Service -Name sshd -StartupType Automatic
    if ((Get-Service sshd).Status -ne 'Running') {
        Start-Service sshd
    }
    Start-Sleep -Seconds 3

    $sshdConfig = Join-Path $env:ProgramData 'ssh\sshd_config'
    if (Test-Path $sshdConfig) {
        Write-Output 'Ensuring PasswordAuthentication yes in sshd_config...'
        $lines = [System.IO.File]::ReadAllLines($sshdConfig)
        $out = [System.Collections.Generic.List[string]]::new()
        $pwLineWritten = $false
        foreach ($line in $lines) {
            if ($line -match '^\s*#\s*PasswordAuthentication') {
                $out.Add('PasswordAuthentication yes') | Out-Null
                $pwLineWritten = $true
            }
            elseif ($line -match '^\s*PasswordAuthentication\s+') {
                $out.Add('PasswordAuthentication yes') | Out-Null
                $pwLineWritten = $true
            }
            else {
                $out.Add($line) | Out-Null
            }
        }
        if (-not $pwLineWritten) {
            $out.Add('PasswordAuthentication yes') | Out-Null
        }
        $utf8NoBom = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllLines($sshdConfig, $out.ToArray(), $utf8NoBom)
    }
    else {
        Write-Warning "sshd_config not found yet at $sshdConfig ; skipping password-auth patch."
    }

    Set-SshFirewallRules

    New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' `
        -Name DefaultShell `
        -Value 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' `
        -PropertyType String -Force | Out-Null

    Restart-Service sshd -Force
    Start-Sleep -Seconds 2

    if (-not (Get-NetTCPConnection -LocalPort 22 -State Listen -ErrorAction SilentlyContinue)) {
        throw 'sshd is not listening on TCP 22 after OpenSSH install.'
    }
    Write-Output 'CONFIRMED: sshd is listening on TCP 22.'
}

Assert-Administrator

if ([string]::IsNullOrWhiteSpace($AdminPassword)) {
    throw 'AdminPassword cannot be empty.'
}

if ($WindowsHostname.Length -gt 15) {
    throw "WindowsHostname '$WindowsHostname' exceeds the 15-character NetBIOS limit."
}

Start-Transcript -Path $LogPath -Append

try {
    Write-Output '========== Phase 1: Set local account passwords =========='
    $securePassword = ConvertTo-SecureString $AdminPassword -AsPlainText -Force

    Write-Output "Setting Administrator password (length $($AdminPassword.Length))..."
    $administrator = Get-LocalUser -Name 'Administrator'
    $administrator | Set-LocalUser -Password $securePassword
    $administrator | Enable-LocalUser

    Write-Output "Creating or updating local user '$AdminUserName'..."
    if (Get-LocalUser -Name $AdminUserName -ErrorAction SilentlyContinue) {
        Set-LocalUser -Name $AdminUserName -Password $securePassword
    }
    else {
        New-LocalUser -Name $AdminUserName `
            -Password $securePassword `
            -FullName $AdminUserName `
            -Description 'Local administrator created by build-lab.ps1' `
            -PasswordNeverExpires `
            -AccountNeverExpires
    }
    Enable-LocalUser -Name $AdminUserName

    if (-not (Get-LocalGroupMember -Group 'Administrators' -Member $AdminUserName -ErrorAction SilentlyContinue)) {
        Add-LocalGroupMember -Group 'Administrators' -Member $AdminUserName
    }

    Confirm-LocalAccountsConfigured -UserName $AdminUserName

    Write-Output '========== Phase 2: Firewall rules =========='
    Set-RdpFirewallRules
    Set-SshFirewallRules
    Set-AppFirewallRules
    Confirm-RdpFirewallRules
    Confirm-SshFirewallRules
    Confirm-AppFirewallRules

    Write-Output '========== Phase 3: OpenSSH Server =========='
    Install-OpenSshServer
    Set-SshFirewallRules
    Confirm-SshFirewallRules

    Write-Output '========== Phase 4: Computer rename =========='
    if ($SkipRename) {
        Write-Output 'Skipping computer rename (-SkipRename).'
    }
    elseif ($env:COMPUTERNAME -ne $WindowsHostname) {
        Write-Output "Renaming computer to $WindowsHostname (was $($env:COMPUTERNAME)); may reboot after bootstrap..."
        Rename-Computer -NewName $WindowsHostname -Force
    }
    else {
        Write-Output "Computer name already $WindowsHostname; skipping rename."
    }

    Write-Output 'Bootstrap complete.'
    Write-Output "Log file: $LogPath"
}
catch {
    Write-Error $_
    throw
}
finally {
    Stop-Transcript
}
