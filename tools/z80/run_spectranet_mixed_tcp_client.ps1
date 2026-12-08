param(
    [string]$Address = "127.0.0.1",
    [int]$Port = 50004,
    [int]$TimeoutSeconds = 120
)

$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
$client = $null
try {
    Write-Host ("[MIXED PROTOCOL TEST] Waiting for {0}:{1} ..." -f $Address, $Port)
    while ([DateTime]::UtcNow -lt $deadline) {
        $candidate = New-Object System.Net.Sockets.TcpClient
        try {
            $candidate.Connect($Address, $Port)
            $client = $candidate
            break
        }
        catch {
            $candidate.Dispose()
            Start-Sleep -Milliseconds 250
        }
    }
    if ($null -eq $client) {
        throw "[MIXED PROTOCOL TEST] TCP listener did not become available."
    }

    $stream = $client.GetStream()
    $stream.ReadTimeout = 15000
    $stream.WriteTimeout = 15000
    $ping = [System.Text.Encoding]::ASCII.GetBytes("PING")
    $stream.Write($ping, 0, $ping.Length)
    $stream.Flush()
    Write-Host "[MIXED PROTOCOL TEST] Sent PING."

    $reply = New-Object byte[] 4
    $offset = 0
    while ($offset -lt 4) {
        $count = $stream.Read($reply, $offset, 4 - $offset)
        if ($count -le 0) { throw "[MIXED PROTOCOL TEST] Connection closed before PONG." }
        $offset += $count
    }
    $text = [System.Text.Encoding]::ASCII.GetString($reply)
    if ($text -ne "PONG") {
        throw ("[MIXED PROTOCOL TEST] Unexpected reply: '{0}'." -f $text)
    }
    Write-Host "[MIXED PROTOCOL TEST] Received PONG."
    Write-Host "[MIXED PROTOCOL TEST] PASS"
}
finally {
    if ($null -ne $client) { $client.Dispose() }
}
