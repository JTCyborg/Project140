$ErrorActionPreference = "Stop"

$address = [System.Net.IPAddress]::Parse("127.0.0.1")
$port = 50002
$udp = New-Object System.Net.Sockets.UdpClient($port)
$remote = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)

try {
    Write-Host "[UDP TEST] Listening on 127.0.0.1:$port"
    Write-Host "[UDP TEST] Start the Spectranet test program in the emulator."

    $peers = @{}
    for ($i = 0; $i -lt 2; $i++) {
        $request = $udp.Receive([ref]$remote)
        $text = [System.Text.Encoding]::ASCII.GetString($request)
        Write-Host "[UDP TEST] Received: $text from $($remote.Address):$($remote.Port)"

        if ($text -cne "PING") {
            throw "Expected PING, received '$text'."
        }
        if ($peers.ContainsKey($remote.Port)) {
            throw "Duplicate source port $($remote.Port); expected two independent sockets."
        }
        $peers[$remote.Port] = [System.Net.IPEndPoint]::new($remote.Address, $remote.Port)
    }

    if ($peers.Count -ne 2) {
        throw "Expected datagrams from two different source ports."
    }

    $response = [System.Text.Encoding]::ASCII.GetBytes("PONG")
    foreach ($peer in $peers.Values) {
        [void]$udp.Send($response, $response.Length, $peer)
        Write-Host "[UDP TEST] Sent: PONG to $($peer.Address):$($peer.Port)"
    }
    Write-Host "[UDP TEST] PASS: two independent UDP sockets"
}
catch {
    Write-Host "[UDP TEST] FAIL: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    $udp.Close()
}
