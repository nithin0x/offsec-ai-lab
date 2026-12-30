<#
.SYNOPSIS
    Configure a Windows lab host for either a Local machine/VM or an AWS EC2 instance.

.DESCRIPTION
    Standalone host configuration for Uncensored AI for Offensive Security.
    Supports two modes:
    - Local : Configures a local Windows VM or bare-metal host (restricts firewall
              rules to Domain and Private profiles by default).
    - AWS   : Configures an AWS EC2 Windows instance (same bootstrap as Terraform
              user_data; allows Domain/Private/Public firewall profiles since AWS
              Security Groups enforce the perimeter, and logs EC2 IMDSv2 metadata).

    Phases:
    1. Set Administrator + local admin user passwords
    2. Windows Firewall: RDP (3389), SSH (22), TCP 8080
    3. Install and configure OpenSSH Server
    4. Optional computer rename

    Tested on Windows Server 2025. Requires Run as Administrator.

.PARAMETER Mode
    Deployment target: 'Local' or 'AWS'. If omitted in an interactive console,
    the script prompts you to choose.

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
    .\build-lab.ps1 -Mode Local -AdminPassword 'YourSecurePassword!'

.EXAMPLE
    .\build-lab.ps1 -Mode AWS -AdminPassword 'YourSecurePassword!' -SkipRename

.EXAMPLE
    .\build-lab.ps1 -Mode AWS -AdminUserName Admin -AdminPassword 'YourSecurePassword!' -WindowsHostname UAI-OffSec
#>
[CmdletBinding()]
param(
    [ValidateSet('Local', 'AWS')]
    [string]$Mode,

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

function Select-DeploymentMode {
    Write-Output '================================================'
    Write-Output '  Windows Lab Host Configuration'
    Write-Output '================================================'
    Write-Output 'Select deployment target:'
    Write-Output '  1) Local - Local VM or bare-metal host (Domain & Private firewall profiles)'
    Write-Output '  2) AWS   - AWS EC2 Windows instance (All firewall profiles + IMDSv2 metadata)'
    $choice = Read-Host 'Enter choice [1-2] (default: 1)'
    switch ($choice) {
        ''      { return 'Local' }
        '1'     { return 'Local' }
        'local' { return 'Local' }
        '2'     { return 'AWS' }
        'aws'   { return 'AWS' }
        default { throw "Invalid mode selection '$choice'. Choose 1 (Local) or 2 (AWS)." }
    }
}

function Get-Ec2Metadata {
    try {
        $token = Invoke-RestMethod -Uri 'http://169.254.169.254/latest/api/token' `
            -Method PUT `
            -Headers @{ 'X-aws-ec2-metadata-token-ttl-seconds' = '60' } `
            -TimeoutSec 2
        $headers = @{ 'X-aws-ec2-metadata-token' = $token }
        $instanceId = Invoke-RestMethod -Uri 'http://169.254.169.254/latest/meta-data/instance-id' `
            -Headers $headers -TimeoutSec 2
        $publicIp = $null
        try {
            $publicIp = Invoke-RestMethod -Uri 'http://169.254.169.254/latest/meta-data/public-ipv4' `
                -Headers $headers -TimeoutSec 2
        }
        catch {
            $publicIp = '<none>'
        }
        return [PSCustomObject]@{
            InstanceId = $instanceId
            PublicIp   = $publicIp
        }
    }
    catch {
        return $null
    }
}

function Set-SshFirewallRules {
    param(
        [string]$RulePrefix,
        [string[]]$Profiles
    )
    $ruleName = "$RulePrefix-Inbound-SSH-22"
    Write-Output "Configuring Windows Firewall for SSH (TCP 22) on profiles: $($Profiles -join ', ')..."
    Set-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -Enabled True -Action Allow `
        -Profile $Profiles -ErrorAction SilentlyContinue
    if (-not (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name $ruleName -DisplayName "$RulePrefix inbound SSH" `
            -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -Enabled True `
            -Profile $Profiles -ErrorAction SilentlyContinue | Out-Null
    }
    else {
        Set-NetFirewallRule -Name $ruleName -Enabled True -Action Allow `
            -Profile $Profiles -ErrorAction SilentlyContinue
    }
}

function Set-RdpFirewallRules {
    param(
        [string]$RulePrefix,
        [string[]]$Profiles
    )
    $ruleName = "$RulePrefix-Inbound-RDP-3389"
    Write-Output "Configuring Windows Firewall for RDP (TCP 3389) on profiles: $($Profiles -join ', ')..."
    Get-NetFirewallRule -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayGroup -eq 'Remote Desktop' -and $_.Direction -eq 'Inbound' } |
        Enable-NetFirewallRule
    if (-not (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name $ruleName `
            -DisplayName "$RulePrefix inbound RDP" `
            -Direction Inbound -Protocol TCP -LocalPort 3389 `
            -Action Allow -Enabled True `
            -Profile $Profiles | Out-Null
    }
    else {
        Set-NetFirewallRule -Name $ruleName -Enabled True -Action Allow `
            -Profile $Profiles -ErrorAction SilentlyContinue
    }
}

function Set-AppFirewallRules {
    param(
        [string]$RulePrefix,
        [string[]]$Profiles
    )
    $ruleName = "$RulePrefix-Inbound-TCP-8080"
    Write-Output "Configuring Windows Firewall for application traffic (TCP 8080) on profiles: $($Profiles -join ', ')..."
    if (-not (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name $ruleName -DisplayName "$RulePrefix inbound TCP 8080" `
            -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow -Enabled True `
            -Profile $Profiles -ErrorAction SilentlyContinue | Out-Null
    }
    else {
        Set-NetFirewallRule -Name $ruleName -Enabled True -Action Allow `
            -Profile $Profiles -ErrorAction SilentlyContinue
    }
}

function Confirm-FirewallRule {
    param(
        [string]$RuleName,
        [int]$Port
    )
    $rule = Get-NetFirewallRule -Name $RuleName -ErrorAction Stop
    if ($rule.Enabled -ne 'True') {
        throw "$RuleName exists but is not enabled."
    }
    $portOk = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule |
        Where-Object { $_.Protocol -eq 'TCP' -and $_.LocalPort -eq $Port }
    if (-not $portOk) {
        throw "$RuleName is not configured for TCP port $Port."
    }
    Write-Output "CONFIRMED: $RuleName allows inbound TCP $Port."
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
    param(
        [string]$RulePrefix,
        [string[]]$Profiles
    )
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

    Set-SshFirewallRules -RulePrefix $RulePrefix -Profiles $Profiles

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

if ([string]::IsNullOrWhiteSpace($Mode)) {
    if ([Environment]::UserInteractive) {
        $Mode = Select-DeploymentMode
    }
    else {
        $Mode = 'Local'
    }
}

if ([string]::IsNullOrWhiteSpace($AdminPassword)) {
    throw 'AdminPassword cannot be empty.'
}

if ($WindowsHostname.Length -gt 15) {
    throw "WindowsHostname '$WindowsHostname' exceeds the 15-character NetBIOS limit."
}

if ($Mode -eq 'AWS') {
    $rulePrefix = 'Terraform'
    $firewallProfiles = @('Domain', 'Private', 'Public')
}
else {
    $rulePrefix = 'OffSecLab'
    $firewallProfiles = @('Domain', 'Private')
}

Start-Transcript -Path $LogPath -Append

try {
    Write-Output "========== Deployment Mode: $Mode =========="
    if ($Mode -eq 'AWS') {
        $ec2 = Get-Ec2Metadata
        if ($ec2) {
            Write-Output "AWS EC2 Metadata: InstanceId=$($ec2.InstanceId), PublicIP=$($ec2.PublicIp)"
        }
        else {
            Write-Warning 'AWS mode selected, but EC2 IMDSv2 metadata was not reachable.'
        }
    }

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
    Set-RdpFirewallRules -RulePrefix $rulePrefix -Profiles $firewallProfiles
    Set-SshFirewallRules -RulePrefix $rulePrefix -Profiles $firewallProfiles
    Set-AppFirewallRules -RulePrefix $rulePrefix -Profiles $firewallProfiles
    Confirm-FirewallRule -RuleName "$rulePrefix-Inbound-RDP-3389" -Port 3389
    Confirm-FirewallRule -RuleName "$rulePrefix-Inbound-SSH-22" -Port 22
    Confirm-FirewallRule -RuleName "$rulePrefix-Inbound-TCP-8080" -Port 8080

    Write-Output '========== Phase 3: OpenSSH Server =========='
    Install-OpenSshServer -RulePrefix $rulePrefix -Profiles $firewallProfiles
    Set-SshFirewallRules -RulePrefix $rulePrefix -Profiles $firewallProfiles
    Confirm-FirewallRule -RuleName "$rulePrefix-Inbound-SSH-22" -Port 22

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

    Write-Output "Bootstrap complete (Mode: $Mode)."
    Write-Output "Log file: $LogPath"
}
catch {
    Write-Error $_
    throw
}
finally {
    Stop-Transcript
}
