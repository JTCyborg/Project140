$ErrorActionPreference = "Stop"

$address = [System.Net.IPAddress]::Parse("127.0.0.1")
$port = 50002
$udp = New-Object System.Net.Sockets.UdpClient($port)
$remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)

try {
    Write-Host "[UDP TEST] Listening on 127.0.0.1:$port"
    Write-Host "[UDP TEST] Start the Spectranet test program in the emulator."

    $request = $udp.Receive([ref]$remote)
    $text = [System.Text.Encoding]::ASCII.GetString($request)
    Write-Host "[UDP TEST] Received: $text from $($remote.Address):$($remote.Port)"

    if ($text -cne "PING") {
        throw "Expected PING, received '$text'."
    }

    $response = [System.Text.Encoding]::ASCII.GetBytes("PONG")
    [void]$udp.Send($response, $response.Length, $remote)
    Write-Host "[UDP TEST] Sent: PONG"
    Write-Host "[UDP TEST] PASS"
}
catch {
    Write-Host "[UDP TEST] FAIL: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    $udp.Close()
}
