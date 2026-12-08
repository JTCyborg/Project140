param(
    [string]$Address = "127.0.0.1",
    [int]$FirstPort = 50002,
    [int]$SecondPort = 50003,
    [int]$ThirdPort = 50004,
    [int]$TimeoutSeconds = 120
)

function Connect-WithRetry {
    param(
        [string]$TargetAddress,
        [int]$TargetPort,
        [DateTime]$Deadline
    )

    Write-Host ("[TCP LISTEN TEST] Waiting for {0}:{1} ..." -f $TargetAddress, $TargetPort)
    while ([DateTime]::UtcNow -lt $Deadline) {
        $candidate = New-Object System.Net.Sockets.TcpClient
        try {
            $candidate.Connect($TargetAddress, $TargetPort)
            Write-Host ("[TCP LISTEN TEST] Connected to {0}:{1}." -f $TargetAddress, $TargetPort)
            return $candidate
        }
        catch {
            $candidate.Dispose()
            Start-Sleep -Milliseconds 250
        }
    }

    throw ("[TCP LISTEN TEST] Could not connect to {0}:{1} before timeout." -f $TargetAddress, $TargetPort)
}

function Read-Exact {
    param(
        [System.IO.Stream]$Stream,
        [int]$Length,
        [string]$Description
    )

    $buffer = New-Object byte[] $Length
    $received = 0
    while ($received -lt $Length) {
        $count = $Stream.Read($buffer, $received, $Length - $received)
        if ($count -le 0) {
            throw "[TCP LISTEN TEST] Connection closed before $Description."
        }
        $received += $count
    }
    return [System.Text.Encoding]::ASCII.GetString($buffer)
}

$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
$client0 = $null
$client1 = $null
$client2 = $null

try {
    # Connect both clients before sending either payload.
    $client0 = Connect-WithRetry -TargetAddress $Address -TargetPort $FirstPort -Deadline $deadline
    $client1 = Connect-WithRetry -TargetAddress $Address -TargetPort $SecondPort -Deadline $deadline
    $client2 = Connect-WithRetry -TargetAddress $Address -TargetPort $ThirdPort -Deadline $deadline

    $stream0 = $client0.GetStream()
    $stream1 = $client1.GetStream()
    $stream2 = $client2.GetStream()
    $stream0.ReadTimeout = 10000
    $stream1.ReadTimeout = 10000
    $stream2.ReadTimeout = 10000
    $stream0.WriteTimeout = 10000
    $stream1.WriteTimeout = 10000
    $stream2.WriteTimeout = 10000

    $ping = [System.Text.Encoding]::ASCII.GetBytes("PING")
    $stream0.Write($ping, 0, $ping.Length)
    $stream0.Flush()
    $stream1.Write($ping, 0, $ping.Length)
    $stream1.Flush()
    $stream2.Write($ping, 0, $ping.Length)
    $stream2.Flush()
    Write-Host "[TCP LISTEN TEST] Sent PING on all three connections."

    $pong0 = Read-Exact -Stream $stream0 -Length 4 -Description "PONG on socket 0"
    $pong1 = Read-Exact -Stream $stream1 -Length 4 -Description "PONG on socket 1"
    $pong2 = Read-Exact -Stream $stream2 -Length 4 -Description "PONG on socket 2"
    if ($pong0 -ne "PONG" -or $pong1 -ne "PONG" -or $pong2 -ne "PONG") {
        throw ("[TCP LISTEN TEST] Unexpected responses: socket 0='{0}', socket 1='{1}', socket 2='{2}'." -f $pong0, $pong1, $pong2)
    }

    Write-Host "[TCP LISTEN TEST] Received PONG on all three connections."
    Write-Host "[TCP LISTEN TEST] PASS"
}
finally {
    if ($null -ne $client0) { $client0.Dispose() }
    if ($null -ne $client1) { $client1.Dispose() }
    if ($null -ne $client2) { $client2.Dispose() }
}
