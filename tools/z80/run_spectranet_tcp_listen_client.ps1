param(
    [string]$Address = "127.0.0.1",
    [int]$Port = 50002,
    [int]$TimeoutSeconds = 120
)

$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
$client = $null

Write-Host "[TCP LISTEN TEST] Waiting for Project140 on $($Address):$Port ..."

while ([DateTime]::UtcNow -lt $deadline) {
    $candidate = New-Object System.Net.Sockets.TcpClient
    try {
        $candidate.Connect($Address, $Port)
        $client = $candidate
        break
    }
    catch {
        $candidate.Dispose()
        Start-Sleep -Milliseconds 500
    }
}

if ($null -eq $client) {
    throw "[TCP LISTEN TEST] Could not connect before timeout. Start the Spectranet test and leave it at PASSIVE LISTEN."
}

try {
    $stream = $client.GetStream()
    $stream.ReadTimeout = 10000
    $stream.WriteTimeout = 10000

    $request = [System.Text.Encoding]::ASCII.GetBytes("PING")
    $stream.Write($request, 0, $request.Length)
    $stream.Flush()
    Write-Host "[TCP LISTEN TEST] Sent PING."

    $response = New-Object byte[] 4
    $received = 0
    while ($received -lt $response.Length) {
        $count = $stream.Read($response, $received, $response.Length - $received)
        if ($count -le 0) {
            throw "[TCP LISTEN TEST] Connection closed before PONG was received."
        }
        $received += $count
    }

    $text = [System.Text.Encoding]::ASCII.GetString($response)
    if ($text -ne "PONG") {
        throw "[TCP LISTEN TEST] Unexpected response: '$text'"
    }

    Write-Host "[TCP LISTEN TEST] Received PONG."
    Write-Host "[TCP LISTEN TEST] PASS"
}
finally {
    if ($null -ne $client) {
        $client.Dispose()
    }
}
