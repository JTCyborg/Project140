$ErrorActionPreference = "Stop"

$address = [System.Net.IPAddress]::Parse("127.0.0.1")
$port = 50001
$listener = New-Object System.Net.Sockets.TcpListener($address, $port)
$client = $null

try {
    $listener.Start()
    Write-Host "[TCP TEST] Listening on 127.0.0.1:$port"
    Write-Host "[TCP TEST] Start the Spectranet test program in the emulator."

    $client = $listener.AcceptTcpClient()
    $client.ReceiveTimeout = 10000
    $client.SendTimeout = 10000
    $stream = $client.GetStream()

    $buffer = New-Object byte[] 4
    $received = 0
    while ($received -lt $buffer.Length) {
        $count = $stream.Read($buffer, $received, $buffer.Length - $received)
        if ($count -le 0) {
            throw "Client disconnected before sending four bytes."
        }
        $received += $count
    }

    $request = [System.Text.Encoding]::ASCII.GetString($buffer)
    Write-Host "[TCP TEST] Received: $request"

    if ($request -cne "PING") {
        throw "Expected PING, received '$request'."
    }

    $response = [System.Text.Encoding]::ASCII.GetBytes("PONG")
    $stream.Write($response, 0, $response.Length)
    $stream.Flush()
    Write-Host "[TCP TEST] Sent: PONG"
    Write-Host "[TCP TEST] PASS"
}
catch {
    Write-Host "[TCP TEST] FAIL: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if ($client -ne $null) {
        $client.Close()
    }
    $listener.Stop()
}
