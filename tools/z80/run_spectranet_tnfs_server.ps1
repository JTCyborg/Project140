param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Root,

    [int]$Port = 16384
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
    throw "TNFS export directory does not exist: $Root"
}

$Root = [System.IO.Path]::GetFullPath((Resolve-Path -LiteralPath $Root).Path)
$RootPrefix = $Root.TrimEnd('\') + '\'

function Read-TnfsString {
    param([byte[]]$Data, [int]$Offset)

    if ($Offset -ge $Data.Length) {
        return ""
    }

    $end = [Array]::IndexOf($Data, [byte]0, $Offset)
    if ($end -lt 0) {
        $end = $Data.Length
    }

    return [System.Text.Encoding]::UTF8.GetString($Data, $Offset, $end - $Offset)
}

function New-TnfsResponse {
    param(
        [int]$SessionId,
        [byte]$Sequence,
        [byte]$Command,
        [byte]$Status,
        [byte[]]$Payload = @()
    )

    [byte[]]$packet = @(
        [byte]($SessionId -band 0xFF),
        [byte](($SessionId -shr 8) -band 0xFF),
        $Sequence,
        $Command,
        $Status
    ) + $Payload

    return ,$packet
}

function Resolve-TnfsPath {
    param(
        [string]$SessionRoot,
        [string]$TnfsPath
    )

    $relative = $TnfsPath.TrimStart([char[]]@('/', '\'))
    $candidate = [System.IO.Path]::GetFullPath(
        [System.IO.Path]::Combine($SessionRoot, $relative)
    )

    if (-not ($candidate.Equals($SessionRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
        $candidate.StartsWith($SessionRoot.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase))) {
        throw "Path is outside the exported directory"
    }

    return $candidate
}

$udp = [System.Net.Sockets.UdpClient]::new($Port)
$sessions = @{}
$nextSessionId = 0x1401

Write-Host "[TNFS] Export root : $Root"
Write-Host "[TNFS] UDP port    : $Port"
Write-Host "[TNFS] Waiting for Spectranet TNFS requests..."
Write-Host "[TNFS] Press Ctrl+C to stop."

try {
    while ($true) {
        $remote = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
        [byte[]]$request = $udp.Receive([ref]$remote)

        if ($request.Length -lt 4) {
            continue
        }

        $sessionId = [int]$request[0] -bor ([int]$request[1] -shl 8)
        [byte]$sequence = $request[2]
        [byte]$command = $request[3]
        [byte[]]$payload = @()
        if ($request.Length -gt 4) {
            $payload = $request[4..($request.Length - 1)]
        }

        $response = $null
        $commandName = "0x{0:X2}" -f $command

        try {
            switch ($command) {
                0x00 {
                    # MOUNT: version (2 bytes), mount path, user, password.
                    if ($request.Length -lt 7) {
                        $response = New-TnfsResponse 0 $sequence $command 0x16
                        break
                    }

                    $mountPath = Read-TnfsString $request 6
                    $relativeMount = $mountPath.TrimStart([char[]]@('/', '\'))
                    $mountRoot = [System.IO.Path]::GetFullPath(
                        [System.IO.Path]::Combine($Root, $relativeMount)
                    )

                    if (-not ($mountRoot.Equals($Root, [System.StringComparison]::OrdinalIgnoreCase) -or
                        $mountRoot.StartsWith($RootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) -or
                        -not (Test-Path -LiteralPath $mountRoot -PathType Container)) {
                        $response = New-TnfsResponse 0 $sequence $command 0x02 ([byte[]]@(0x00, 0x01))
                        Write-Host "[TNFS] MOUNT rejected from $($remote.Address): $mountPath"
                        break
                    }

                    do {
                        $nextSessionId = ($nextSessionId + 1) -band 0xFFFF
                        if ($nextSessionId -eq 0) { $nextSessionId = 1 }
                    } while ($sessions.ContainsKey($nextSessionId))

                    $sessions[$nextSessionId] = @{
                        Address = $remote.Address.ToString()
                        Root = $mountRoot
                        Directories = @{}
                        NextDirectory = 0
                        Files = @{}
                        NextFile = 0
                    }

                    # TNFS 1.0, minimum retry delay 0 ms.
                    $response = New-TnfsResponse $nextSessionId $sequence $command 0x00 ([byte[]]@(0x01, 0x00, 0x00))
                    Write-Host ("[TNFS] MOUNT OK sid=0x{0:X4} from {1}, root={2}" -f $nextSessionId, $remote.Address, $mountRoot)
                    break
                }

                default {
                    if (-not $sessions.ContainsKey($sessionId) -or
                        $sessions[$sessionId].Address -ne $remote.Address.ToString()) {
                        $response = New-TnfsResponse 0 $sequence $command 0xFF
                        break
                    }

                    $session = $sessions[$sessionId]

                    switch ($command) {
                        0x01 {
                            # UMOUNT
                            foreach ($stream in $session.Files.Values) {
                                if ($null -ne $stream) { $stream.Dispose() }
                            }
                            $response = New-TnfsResponse $sessionId $sequence $command 0x00
                            [void]$sessions.Remove($sessionId)
                            Write-Host ("[TNFS] UMOUNT sid=0x{0:X4}" -f $sessionId)
                        }

                        0x10 {
                            # OPENDIR
                            $directoryPath = Read-TnfsString $request 4
                            $fullPath = Resolve-TnfsPath $session.Root $directoryPath

                            if (-not (Test-Path -LiteralPath $fullPath -PathType Container)) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x02
                                break
                            }

                            $items = @(Get-ChildItem -LiteralPath $fullPath -Force |
                                Where-Object { $_.Name -ne "." -and $_.Name -ne ".." -and
                                    -not ($_.Attributes -band [System.IO.FileAttributes]::Hidden) } |
                                Sort-Object @{ Expression = { if ($_.PSIsContainer) { 0 } else { 1 } } },
                                            @{ Expression = { $_.Name.ToUpperInvariant() } })

                            $handle = [int]$session.NextDirectory
                            $session.NextDirectory = ($handle + 1) -band 0xFF
                            while ($session.Directories.ContainsKey($handle)) {
                                $handle = [int]$session.NextDirectory
                                $session.NextDirectory = ($handle + 1) -band 0xFF
                            }

                            $session.Directories[$handle] = @{
                                Entries = @($items | ForEach-Object { $_.Name })
                                Index = 0
                            }

                            $response = New-TnfsResponse $sessionId $sequence $command 0x00 ([byte[]]@([byte]$handle))
                            Write-Host ("[TNFS] OPENDIR sid=0x{0:X4} handle={1} path={2} entries={3}" -f $sessionId, $handle, $directoryPath, $items.Count)
                        }

                        0x11 {
                            # READDIR
                            if ($payload.Length -lt 1) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x06
                                break
                            }

                            $handle = [int]$payload[0]
                            if (-not $session.Directories.ContainsKey($handle)) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x06
                                break
                            }

                            $directory = $session.Directories[$handle]
                            if ($directory.Index -ge $directory.Entries.Count) {
                                # TNFS EOF
                                $response = New-TnfsResponse $sessionId $sequence $command 0x21
                            }
                            else {
                                $name = [string]$directory.Entries[$directory.Index]
                                $directory.Index++
                                [byte[]]$nameBytes = [System.Text.Encoding]::UTF8.GetBytes($name + [char]0)
                                $response = New-TnfsResponse $sessionId $sequence $command 0x00 $nameBytes
                                Write-Host "[TNFS] READDIR handle=$handle name=$name"
                            }
                        }

                        0x12 {
                            # CLOSEDIR
                            if ($payload.Length -lt 1) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x06
                                break
                            }

                            $handle = [int]$payload[0]
                            if ($session.Directories.ContainsKey($handle)) {
                                # Hashtable.Remove() returns no value in PowerShell;
                                # test existence separately before removing the handle.
                                [void]$session.Directories.Remove($handle)
                                $response = New-TnfsResponse $sessionId $sequence $command 0x00
                                Write-Host "[TNFS] CLOSEDIR handle=$handle"
                            }
                            else {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x06
                                Write-Host "[TNFS] CLOSEDIR unknown handle=$handle"
                            }
                        }

                        0x29 {
                            # OPEN, read-only (TNFS flags 0x0001).
                            if ($payload.Length -lt 5) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x16
                                break
                            }

                            $flags = [int]$payload[0] -bor ([int]$payload[1] -shl 8)
                            if (($flags -band 0x0003) -ne 0x0001) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x05
                                break
                            }

                            $filePath = Read-TnfsString $request 8
                            $fullPath = Resolve-TnfsPath $session.Root $filePath
                            if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x02
                                break
                            }

                            $handle = [int]$session.NextFile
                            $session.NextFile = ($handle + 1) -band 0xFF
                            while ($session.Files.ContainsKey($handle)) {
                                $handle = [int]$session.NextFile
                                $session.NextFile = ($handle + 1) -band 0xFF
                            }

                            $stream = [System.IO.File]::Open(
                                $fullPath,
                                [System.IO.FileMode]::Open,
                                [System.IO.FileAccess]::Read,
                                [System.IO.FileShare]::Read
                            )
                            $session.Files[$handle] = $stream
                            $response = New-TnfsResponse $sessionId $sequence $command 0x00 ([byte[]]@([byte]$handle))
                            Write-Host ("[TNFS] OPEN sid=0x{0:X4} handle={1} path={2}" -f $sessionId, $handle, $filePath)
                        }

                        0x21 {
                            # READ: handle + requested byte count (little endian).
                            if ($payload.Length -lt 3) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x16
                                break
                            }

                            $handle = [int]$payload[0]
                            if (-not $session.Files.ContainsKey($handle)) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x09
                                break
                            }

                            $requested = [int]$payload[1] -bor ([int]$payload[2] -shl 8)
                            $countLimit = [Math]::Min($requested, 1000)
                            $buffer = [byte[]]::new($countLimit)
                            $count = 0
                            while ($count -lt $countLimit) {
                                $readNow = $session.Files[$handle].Read($buffer, $count, $countLimit - $count)
                                if ($readNow -le 0) { break }
                                $count += $readNow
                            }
                            if ($count -eq 0) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x21
                            }
                            else {
                                [byte[]]$readPayload = @(
                                    [byte]($count -band 0xFF),
                                    [byte](($count -shr 8) -band 0xFF)
                                ) + $buffer[0..($count - 1)]
                                $response = New-TnfsResponse $sessionId $sequence $command 0x00 $readPayload
                            }
                            Write-Host "[TNFS] READ handle=$handle bytes=$count"
                        }

                        0x23 {
                            # CLOSE
                            if ($payload.Length -lt 1) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x09
                                break
                            }

                            $handle = [int]$payload[0]
                            if (-not $session.Files.ContainsKey($handle)) {
                                $response = New-TnfsResponse $sessionId $sequence $command 0x09
                                break
                            }

                            $session.Files[$handle].Dispose()
                            [void]$session.Files.Remove($handle)
                            $response = New-TnfsResponse $sessionId $sequence $command 0x00
                            Write-Host "[TNFS] CLOSE handle=$handle"
                        }

                        default {
                            # ENOSYS: operation not implemented by this test server.
                            $response = New-TnfsResponse $sessionId $sequence $command 0x26
                            Write-Host "[TNFS] Unsupported command $commandName"
                        }
                    }
                }
            }
        }
        catch {
            Write-Host "[TNFS] Request $commandName failed: $($_.Exception.Message)" -ForegroundColor Yellow
            if ($command -eq 0x00) {
                $response = New-TnfsResponse 0 $sequence $command 0x02 ([byte[]]@(0x00, 0x01))
            }
            else {
                $response = New-TnfsResponse $sessionId $sequence $command 0x05
            }
        }

        if ($null -ne $response) {
            [void]$udp.Send([byte[]]$response, $response.Length, $remote)
        }
    }
}
finally {
    $udp.Close()
    Write-Host "[TNFS] Server stopped."
}
