param(
    [int]$Port = 16384,
    [int]$TimeoutMs = 3000,
    [string]$OutputPath = ""
)

$ErrorActionPreference = "Stop"

$servers = @(
    @{ Host = "vexed4.alioth.net";       Source = "Spectranet original public server" },
    @{ Host = "boot.speccytools.org";    Source = "Spectranet decentralized TNFS index boot server" },
    @{ Host = "tnfs.bytedelight.com";    Source = "ByteDelight official server" },
    @{ Host = "tnfs.markround.com";     Source = "Mark Round games and software archive" },
    @{ Host = "nihirash.net";           Source = "Gopher client" },
    @{ Host = "szeliga.zapto.org";      Source = "IRC client and game list" },
    @{ Host = "zx.cm7.ch";              Source = "Online feeds" },
    @{ Host = "sickbay.ddns.net";       Source = "Sickbay TNFS" },
    @{ Host = "retrojen.org";           Source = "Experimental TNFS site" },
    @{ Host = "zx.zapto.org";           Source = "ZX BASIC archive" },
    @{ Host = "tnfs.millhill.org";      Source = "Kupo/TOSEC archive" },
    @{ Host = "irata.online";           Source = "IRATA/PLATOTerm" },
    @{ Host = "zx.desertkun.in";        Source = "ZX Spectrum web browser resources" },
    @{ Host = "zx.kupo.be";             Source = "Legacy public server list" },
    @{ Host = "zxnet.zapto.org";        Source = "Legacy public server list" },
    @{ Host = "nugget.no-ip.biz";       Source = "Legacy public server list" }
)

$script:Sequence = 0
$script:LogLines = [System.Collections.Generic.List[string]]::new()
$script:Passed = 0
$script:Failed = 0

function Write-Log {
    param([string]$Message)
    Write-Host $Message
    $script:LogLines.Add($Message)
}

function Invoke-TnfsRequest {
    param(
        [System.Net.Sockets.UdpClient]$Client,
        [int]$SessionId,
        [byte]$Command,
        [byte[]]$Payload = @()
    )

    $script:Sequence = ($script:Sequence + 1) -band 0xFF
    [byte]$sequence = $script:Sequence

    [byte[]]$header = @(
        [byte]($SessionId -band 0xFF),
        [byte](($SessionId -shr 8) -band 0xFF),
        $sequence,
        $Command
    )
    [byte[]]$packet = $header + $Payload

    [void]$Client.Send($packet, $packet.Length)

    $remote = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
    [byte[]]$response = $Client.Receive([ref]$remote)

    if ($response.Length -lt 5) {
        throw ("Short TNFS response ({0} bytes)" -f $response.Length)
    }
    if ($response[2] -ne $sequence -or $response[3] -ne $Command) {
        throw ("TNFS response mismatch: seq={0:X2}, cmd={1:X2}" -f $response[2], $response[3])
    }

    return [pscustomobject]@{
        SessionId = [int]$response[0] -bor ([int]$response[1] -shl 8)
        Sequence  = [int]$response[2]
        Command   = [int]$response[3]
        Status    = [int]$response[4]
        Payload   = if ($response.Length -gt 5) { [byte[]]$response[5..($response.Length - 1)] } else { [byte[]]@() }
    }
}

function Get-TnfsStatusName {
    param([int]$Status)
    switch ($Status) {
        0x00 { "OK" }
        0x21 { "EOF" }
        0x02 { "ENOENT" }
        0x05 { "E2BIG" }
        0x06 { "EBADF" }
        0x0E { "EINVAL" }
        0x16 { "ENOSYS" }
        0xFF { "Invalid TNFS handle" }
        default { "0x{0:X2}" -f $Status }
    }
}

Write-Log "Project140 public TNFS probe"
Write-Log ("Started: {0:yyyy-MM-dd HH:mm:ss zzz}" -f (Get-Date))
Write-Log ("Target: UDP/{0}, timeout {1} ms" -f $Port, $TimeoutMs)
Write-Log "Checks: DNS, MOUNT, OPENDIR, READDIR (up to 5 names), CLOSEDIR, UMOUNT"
Write-Log ""

foreach ($server in $servers) {
    $hostName = [string]$server.Host
    $client = $null
    $sessionId = 0
    $directoryHandle = $null
    $mounted = $false
    $directoryOpen = $false
    $serverPassed = $false

    Write-Log ("[{0}] {1}" -f $hostName, $server.Source)

    try {
        $address = [System.Net.Dns]::GetHostAddresses($hostName) |
            Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
            Select-Object -First 1

        if ($null -eq $address) {
            throw "No IPv4 address returned by DNS"
        }

        Write-Log ("  DNS: {0}" -f $address.IPAddressToString)

        $client = [System.Net.Sockets.UdpClient]::new([System.Net.Sockets.AddressFamily]::InterNetwork)
        $client.Client.ReceiveTimeout = $TimeoutMs
        $client.Client.SendTimeout = $TimeoutMs
        $client.Connect($address, $Port)

        # MOUNT request: TNFS 1.0, source "/", empty username and password.
        [byte[]]$mountPayload = @(0x00, 0x01, 0x2F, 0x00, 0x00, 0x00)
        $mount = Invoke-TnfsRequest -Client $client -SessionId 0 -Command 0x00 -Payload $mountPayload
        if ($mount.Status -ne 0) {
            throw ("MOUNT rejected: {0}" -f (Get-TnfsStatusName $mount.Status))
        }
        $sessionId = $mount.SessionId
        if ($sessionId -eq 0) {
            throw "MOUNT returned an invalid zero session ID"
        }
        $mounted = $true
        Write-Log ("  MOUNT: OK (session {0:X4})" -f $sessionId)

        # OPENDIR "/" and collect a few names. This is a read-only probe.
        [byte[]]$rootPayload = @(0x2F, 0x00)
        $openDir = Invoke-TnfsRequest -Client $client -SessionId $sessionId -Command 0x10 -Payload $rootPayload
        if ($openDir.Status -ne 0 -or $openDir.Payload.Length -lt 1) {
            throw ("OPENDIR failed: {0}" -f (Get-TnfsStatusName $openDir.Status))
        }
        $directoryHandle = [int]$openDir.Payload[0]
        $directoryOpen = $true
        Write-Log ("  OPENDIR: OK (handle {0})" -f $directoryHandle)

        $names = [System.Collections.Generic.List[string]]::new()
        $reachedEof = $false
        for ($i = 0; $i -lt 5; $i++) {
            [byte[]]$readPayload = @([byte]$directoryHandle)
            $readDir = Invoke-TnfsRequest -Client $client -SessionId $sessionId -Command 0x11 -Payload $readPayload

            if ($readDir.Status -eq 0x21) {
                $reachedEof = $true
                break
            }
            if ($readDir.Status -ne 0) {
                throw ("READDIR failed: {0}" -f (Get-TnfsStatusName $readDir.Status))
            }

            $end = [Array]::IndexOf($readDir.Payload, [byte]0)
            if ($end -lt 0) { $end = $readDir.Payload.Length }
            $name = [System.Text.Encoding]::UTF8.GetString($readDir.Payload, 0, $end)
            $names.Add($name)
        }

        if ($names.Count -gt 0) {
            Write-Log ("  READDIR: OK ({0})" -f ($names -join ", "))
        }
        elseif ($reachedEof) {
            Write-Log "  READDIR: OK (empty root directory)"
        }
        else {
            throw "READDIR returned no names and did not report EOF"
        }

        $closeDir = Invoke-TnfsRequest -Client $client -SessionId $sessionId -Command 0x12 -Payload ([byte[]]@([byte]$directoryHandle))
        if ($closeDir.Status -ne 0) {
            throw ("CLOSEDIR failed: {0}" -f (Get-TnfsStatusName $closeDir.Status))
        }
        $directoryOpen = $false
        Write-Log "  CLOSEDIR: OK"

        $unmount = Invoke-TnfsRequest -Client $client -SessionId $sessionId -Command 0x01
        if ($unmount.Status -ne 0) {
            throw ("UMOUNT failed: {0}" -f (Get-TnfsStatusName $unmount.Status))
        }
        $mounted = $false
        Write-Log "  UMOUNT: OK"

        $serverPassed = $true
        $script:Passed++
        Write-Log "  RESULT: PASS"
    }
    catch {
        $script:Failed++
        Write-Log ("  RESULT: FAIL - {0}" -f $_.Exception.Message)

        if ($null -ne $client -and $mounted) {
            try {
                if ($directoryOpen -and $null -ne $directoryHandle) {
                    [void](Invoke-TnfsRequest -Client $client -SessionId $sessionId -Command 0x12 -Payload ([byte[]]@([byte]$directoryHandle)))
                }
                [void](Invoke-TnfsRequest -Client $client -SessionId $sessionId -Command 0x01)
            }
            catch {
                Write-Log ("  Cleanup warning: {0}" -f $_.Exception.Message)
            }
        }
    }
    finally {
        if ($null -ne $client) {
            $client.Close()
        }
    }

    Write-Log ""
}

Write-Log ("SUMMARY: {0} PASS, {1} FAIL, {2} total" -f $script:Passed, $script:Failed, $servers.Count)
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $OutputPath = Join-Path $repoRoot "public_tnfs_probe.txt"
}
$fullOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
Write-Log ("Log saved: {0}" -f $fullOutputPath)
$script:LogLines | Set-Content -LiteralPath $fullOutputPath -Encoding UTF8

if ($script:Failed -gt 0) {
    exit 1
}
exit 0
