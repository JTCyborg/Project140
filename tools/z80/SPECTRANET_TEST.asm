; Project140 Spectranet / W5100 hardware smoke test
; Builds a bootable TR-DOS image with BOOT.B autostart loader.
; The test reports every checkpoint through emulator Port #EF.
;
; Checks:
;   1. Physical W5100 TX/RX buffer page mapping through page A and page B.
;   2. W5100 VERSIONR (51h).
;   3. Writable common register GAR[0].
;   4. TCP socket OPEN/CONNECT/SEND/RECEIVE/CLOSE against the local
;      Windows loopback server in run_spectranet_tcp_server.ps1.
;   5. UDP socket OPEN/SEND/RECEIVE/CLOSE, including the 8-byte RX header.
;
        DEVICE ZXSPECTRUM128
        EMPTYTRD "SpectranetTest.TRD"

        ORG $8000
START:
        di
        xor a
        out (254),a
        ld hl,MSG
        call EFPRINT

        ; Enable the Spectranet memory overlay before accessing 1000h/2000h.
        ; The test program runs at 8000h, outside the overlay, so it can safely
        ; keep executing while the lower 16 KiB is mapped to Spectranet.
        ld a,$01
        ld bc,$033B
        out (c),a

        ; W5100 buffer pages are physically mapped independently of the
        ; register page. Verify page A (1000h window) first.
        ld a,$44
        ld bc,$003B
        out (c),a
        ld a,$A5
        ld ($1000),a
        ld a,($1000)
        cp $A5
        jp nz,FAIL_PAGE_A
        ld hl,MSG_PAGE_A
        call EFPRINT

        ; Verify page B (2000h window) uses the same physical page selector.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld a,$5A
        ld ($2000),a
        ld a,($2000)
        cp $5A
        jp nz,FAIL_PAGE_B
        ld hl,MSG_PAGE_B
        call EFPRINT

        ; Restore page A to W5100 common/socket registers (physical page 40h).
        ld a,$40
        ld bc,$003B
        out (c),a

        ; VERSIONR is read-only and must identify a W5100 as 51h.
        ld a,($1022)
        cp $51
        jp nz,FAIL_VERSION
        ld hl,MSG_VERSION
        call EFPRINT

        ; GAR[0] is writable. Verify the register window and write path.
        ld a,$C0
        ld ($1001),a
        ld a,($1001)
        cp $C0
        jp nz,FAIL_COMMON
        ld hl,MSG_COMMON
        call EFPRINT

        ; Open TCP socket 0 and verify INIT status.
        ld a,$01
        ld ($1400),a            ; Sn_MR = TCP
        ld a,$C3
        ld ($1404),a            ; Sn_PORT = C350h (50000)
        ld a,$50
        ld ($1405),a
        ld a,$01
        ld ($1401),a            ; Sn_CR = OPEN
        ld a,($1403)            ; Sn_SR
        cp $13
        jp nz,FAIL_OPEN
        ld hl,MSG_OPEN
        call EFPRINT

        ; Connect socket 0 to the local Windows TCP test server.
        ; Local endpoint: 127.0.0.1:50001, source port remains 50000.
        ld a,$7F
        ld ($140C),a
        xor a
        ld ($140D),a
        ld ($140E),a
        ld a,$01
        ld ($140F),a
        ld a,$C3
        ld ($1410),a
        ld a,$51
        ld ($1411),a
        ld a,$04
        ld ($1401),a            ; Sn_CR = CONNECT

        ld b,100
WAIT_CONNECT:
        ld a,($1403)
        cp $17
        jp z,CONNECTED
        ld a,($1402)
        and $08                ; Sn_IR_TIMEOUT
        jp nz,FAIL_CONNECT
        call WAIT_TICK
        djnz WAIT_CONNECT
        jp FAIL_CONNECT

CONNECTED:
        ; Page B = 44h exposes socket 0 TX buffer at 2000h.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld a,'P'
        ld ($2000),a
        ld a,'I'
        ld ($2001),a
        ld a,'N'
        ld ($2002),a
        ld a,'G'
        ld ($2003),a
        xor a
        ld ($1424),a            ; Sn_TX_WR = 0004h
        ld a,$04
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; Sn_CR = SEND

        ld b,100
WAIT_SEND:
        ld a,($1402)
        and $10                ; Sn_IR_SEND_OK
        jp nz,SEND_COMPLETE
        ld a,($1402)
        and $08                ; Sn_IR_TIMEOUT
        jp nz,FAIL_SEND
        call WAIT_TICK
        djnz WAIT_SEND
        jp FAIL_SEND

SEND_COMPLETE:
        ld hl,MSG_TCP_SEND
        call EFPRINT

        ; Wait for four response bytes from the host server.
        ld b,100
WAIT_RESPONSE:
        ld a,($1426)            ; Sn_RX_RSR high byte
        or a
        jp nz,RESPONSE_READY
        ld a,($1427)            ; Sn_RX_RSR low byte
        cp 4
        jp nc,RESPONSE_READY
        call WAIT_TICK
        djnz WAIT_RESPONSE
        jp FAIL_RESPONSE

RESPONSE_READY:
        ; Page B = 46h exposes socket 0 RX buffer at 2000h.
        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2000)
        cp 'P'
        jp nz,FAIL_DATA
        ld a,($2001)
        cp 'O'
        jp nz,FAIL_DATA
        ld a,($2002)
        cp 'N'
        jp nz,FAIL_DATA
        ld a,($2003)
        cp 'G'
        jp nz,FAIL_DATA
        ld hl,MSG_TCP_RECV
        call EFPRINT

        ; Commit consumption of the four received bytes.
        xor a
        ld ($1428),a            ; Sn_RX_RD = 0004h
        ld a,$04
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; Sn_CR = RECV

        ; Close socket 0 and verify CLOSED status.
        ld a,$10
        ld ($1401),a            ; Sn_CR = CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_CLOSE
        ld hl,MSG_CLOSE
        call EFPRINT

        ; UDP socket 0: send PING to the local Windows UDP echo server.
        ; The W5100 RX buffer must prepend the 8-byte UDP source header.
        ld a,$02
        ld ($1400),a            ; Sn_MR = UDP
        ld a,$C3
        ld ($1404),a            ; Sn_PORT = C350h (50000)
        ld a,$50
        ld ($1405),a
        ld a,$01
        ld ($1401),a            ; Sn_CR = OPEN
        ld a,($1403)
        cp $22
        jp nz,FAIL_UDP_OPEN

        ; Destination 127.0.0.1:50002
        ld a,$7F
        ld ($140C),a
        xor a
        ld ($140D),a
        ld ($140E),a
        ld a,$01
        ld ($140F),a
        ld a,$C3
        ld ($1410),a
        ld a,$52
        ld ($1411),a

        ; Page B = 44h exposes socket 0 TX buffer.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld a,'P'
        ld ($2000),a
        ld a,'I'
        ld ($2001),a
        ld a,'N'
        ld ($2002),a
        ld a,'G'
        ld ($2003),a
        xor a
        ld ($1424),a            ; Sn_TX_WR = 0004h
        ld a,$04
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; Sn_CR = SEND

        ld b,100
WAIT_UDP_SEND:
        ld a,($1402)
        and $10                ; Sn_IR_SEND_OK
        jp nz,UDP_SEND_COMPLETE
        ld a,($1402)
        and $08                ; Sn_IR_TIMEOUT
        jp nz,FAIL_UDP_SEND
        call WAIT_TICK
        djnz WAIT_UDP_SEND
        jp FAIL_UDP_SEND

UDP_SEND_COMPLETE:
        ld hl,MSG_UDP_SEND
        call EFPRINT

        ; A UDP datagram is received with an 8-byte source header + 4 bytes.
        ld b,100
WAIT_UDP_RESPONSE:
        ld a,($1426)            ; Sn_RX_RSR high byte
        or a
        jp nz,UDP_RESPONSE_READY
        ld a,($1427)            ; Sn_RX_RSR low byte
        cp 12
        jp nc,UDP_RESPONSE_READY
        call WAIT_TICK
        djnz WAIT_UDP_RESPONSE
        jp FAIL_UDP_RESPONSE

UDP_RESPONSE_READY:
        ; Page B = 46h exposes socket 0 RX buffer.
        ld a,$46
        ld bc,$013B
        out (c),a
        ; Validate source address and UDP payload length in the 8-byte header.
        ld a,($2000)
        cp $7F
        jp nz,FAIL_UDP_HEADER
        ld a,($2001)
        or a
        jp nz,FAIL_UDP_HEADER
        ld a,($2002)
        or a
        jp nz,FAIL_UDP_HEADER
        ld a,($2003)
        cp $01
        jp nz,FAIL_UDP_HEADER
        ld a,($2006)
        or a
        jp nz,FAIL_UDP_HEADER
        ld a,($2007)
        cp $04
        jp nz,FAIL_UDP_HEADER

        ; Validate PONG after the 8-byte UDP header.
        ld a,($2008)
        cp 'P'
        jp nz,FAIL_UDP_DATA
        ld a,($2009)
        cp 'O'
        jp nz,FAIL_UDP_DATA
        ld a,($200A)
        cp 'N'
        jp nz,FAIL_UDP_DATA
        ld a,($200B)
        cp 'G'
        jp nz,FAIL_UDP_DATA
        ld hl,MSG_UDP_RECV
        call EFPRINT

        ; Consume the complete 12-byte UDP frame (header + payload).
        xor a
        ld ($1428),a            ; Sn_RX_RD = 000Ch
        ld a,$0C
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; Sn_CR = RECV

        ld a,$10
        ld ($1401),a            ; Sn_CR = CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_UDP_CLOSE
        ld hl,MSG_UDP_CLOSE
        call EFPRINT

        ; Open two UDP sockets concurrently. Socket 0 uses TX/RX pages 44h/46h;
        ; socket 1 uses pages 45h/47h. Distinct local ports identify each peer.
        ld a,$02
        ld ($1400),a            ; S0 UDP
        ld a,$C3
        ld ($1404),a            ; S0 local port 50000
        ld a,$50
        ld ($1405),a
        ld a,$01
        ld ($1401),a            ; S0 OPEN
        ld a,($1403)
        cp $22
        jp nz,FAIL_MULTI_OPEN

        ld a,$02
        ld ($1500),a            ; S1 UDP
        ld a,$C3
        ld ($1504),a            ; S1 local port 50003
        ld a,$53
        ld ($1505),a
        ld a,$01
        ld ($1501),a            ; S1 OPEN
        ld a,($1503)
        cp $22
        jp nz,FAIL_MULTI_OPEN

        ; Both sockets target the same UDP echo server.
        ld a,$7F
        ld ($140C),a
        ld ($150C),a
        xor a
        ld ($140D),a
        ld ($140E),a
        ld ($150D),a
        ld ($150E),a
        ld a,$01
        ld ($140F),a
        ld ($150F),a
        ld a,$C3
        ld ($1410),a
        ld ($1510),a
        ld a,$52
        ld ($1411),a
        ld ($1511),a

        ; Socket 0 TX buffer is page 44h.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld a,'P'
        ld ($2000),a
        ld a,'I'
        ld ($2001),a
        ld a,'N'
        ld ($2002),a
        ld a,'G'
        ld ($2003),a
        xor a
        ld ($1424),a
        ld a,$04
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; S0 SEND

        ; Socket 1 TX buffer is page 45h.
        ld a,$45
        ld bc,$013B
        out (c),a
        ld a,'P'
        ld ($2000),a
        ld a,'I'
        ld ($2001),a
        ld a,'N'
        ld ($2002),a
        ld a,'G'
        ld ($2003),a
        xor a
        ld ($1524),a
        ld a,$04
        ld ($1525),a
        ld a,$20
        ld ($1501),a            ; S1 SEND

        ; Wait for SEND_OK on both sockets.
        ld b,100
WAIT_MULTI_SEND:
        ld a,($1402)
        and $10
        jp z,MULTI_SEND_S0_PENDING
        ld a,($1502)
        and $10
        jp nz,MULTI_SEND_COMPLETE
MULTI_SEND_S0_PENDING:
        call WAIT_TICK
        djnz WAIT_MULTI_SEND
        jp FAIL_MULTI_SEND

MULTI_SEND_COMPLETE:
        ; Wait until both sockets have at least 12 RX bytes (8-byte header + PONG).
        ld b,100
WAIT_MULTI_RX:
        ld a,($1426)
        or a
        jp nz,MULTI_RX_S0_READY
        ld a,($1427)
        cp 12
        jp nc,MULTI_RX_S0_READY
        jp MULTI_RX_S1_CHECK
MULTI_RX_S0_READY:
        ld a,($1526)
        or a
        jp nz,MULTI_RX_BOTH_READY
        ld a,($1527)
        cp 12
        jp nc,MULTI_RX_BOTH_READY
MULTI_RX_S1_CHECK:
        call WAIT_TICK
        djnz WAIT_MULTI_RX
        jp FAIL_MULTI_RX

MULTI_RX_BOTH_READY:
        ; Verify socket 0 received its own datagram on RX page 46h.
        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2000)
        cp $7F
        jp nz,FAIL_MULTI_DATA
        ld a,($2007)
        cp $04
        jp nz,FAIL_MULTI_DATA
        ld a,($2008)
        cp 'P'
        jp nz,FAIL_MULTI_DATA
        ld a,($2009)
        cp 'O'
        jp nz,FAIL_MULTI_DATA
        ld a,($200A)
        cp 'N'
        jp nz,FAIL_MULTI_DATA
        ld a,($200B)
        cp 'G'
        jp nz,FAIL_MULTI_DATA

        ; Verify socket 1 received its own datagram on RX page 47h.
        ld a,$47
        ld bc,$013B
        out (c),a
        ld a,($2000)
        cp $7F
        jp nz,FAIL_MULTI_DATA
        ld a,($2007)
        cp $04
        jp nz,FAIL_MULTI_DATA
        ld a,($2008)
        cp 'P'
        jp nz,FAIL_MULTI_DATA
        ld a,($2009)
        cp 'O'
        jp nz,FAIL_MULTI_DATA
        ld a,($200A)
        cp 'N'
        jp nz,FAIL_MULTI_DATA
        ld a,($200B)
        cp 'G'
        jp nz,FAIL_MULTI_DATA

        ld hl,MSG_MULTI
        call EFPRINT

        ; Consume each socket's complete UDP frame and close both sockets.
        xor a
        ld ($1428),a
        ld a,$0C
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; S0 RECV
        xor a
        ld ($1528),a
        ld a,$0C
        ld ($1529),a
        ld a,$40
        ld ($1501),a            ; S1 RECV
        ld a,$10
        ld ($1401),a            ; S0 CLOSE
        ld ($1501),a            ; S1 CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_MULTI_CLOSE
        ld a,($1503)
        or a
        jp nz,FAIL_MULTI_CLOSE
        ld hl,MSG_MULTI_CLOSE
        call EFPRINT

        ld hl,MSG_OK
        call EFPRINT
        jp HALT

FAIL_PAGE_A:
        ld hl,ERR_PAGE_A
        jr REPORT_FAIL
FAIL_PAGE_B:
        ld hl,ERR_PAGE_B
        jr REPORT_FAIL
FAIL_VERSION:
        ld hl,ERR_VERSION
        jr REPORT_FAIL
FAIL_COMMON:
        ld hl,ERR_COMMON
        jr REPORT_FAIL
FAIL_OPEN:
        ld hl,ERR_OPEN
        jr REPORT_FAIL
FAIL_CLOSE:
        ld hl,ERR_CLOSE
        jp REPORT_FAIL
FAIL_UDP_OPEN:
        ld hl,ERR_UDP_OPEN
        jp REPORT_FAIL
FAIL_UDP_SEND:
        ld hl,ERR_UDP_SEND
        jp UDP_NETWORK_FAIL
FAIL_UDP_RESPONSE:
        ld hl,ERR_UDP_RESPONSE
        jp UDP_NETWORK_FAIL
FAIL_UDP_HEADER:
        ld hl,ERR_UDP_HEADER
        jp UDP_NETWORK_FAIL
FAIL_UDP_DATA:
        ld hl,ERR_UDP_DATA
        jp UDP_NETWORK_FAIL
FAIL_UDP_CLOSE:
        ld hl,ERR_UDP_CLOSE
        jp REPORT_FAIL
FAIL_MULTI_OPEN:
        ld hl,ERR_MULTI_OPEN
        jp MULTI_NETWORK_FAIL
FAIL_MULTI_SEND:
        ld hl,ERR_MULTI_SEND
        jp MULTI_NETWORK_FAIL
FAIL_MULTI_RX:
        ld hl,ERR_MULTI_RX
        jp MULTI_NETWORK_FAIL
FAIL_MULTI_DATA:
        ld hl,ERR_MULTI_DATA
        jp MULTI_NETWORK_FAIL
FAIL_MULTI_CLOSE:
        ld hl,ERR_MULTI_CLOSE
        jp REPORT_FAIL
MULTI_NETWORK_FAIL:
        push hl
        ld a,$10
        ld ($1401),a
        ld ($1501),a
        pop hl
        jp REPORT_FAIL
UDP_NETWORK_FAIL:
        push hl
        ld a,$10
        ld ($1401),a            ; Close UDP socket before reporting failure.
        pop hl
        jp REPORT_FAIL
FAIL_CONNECT:
        ld hl,ERR_CONNECT
        jp NETWORK_FAIL
FAIL_SEND:
        ld hl,ERR_SEND
        jp NETWORK_FAIL
FAIL_RESPONSE:
        ld hl,ERR_RESPONSE
        jp NETWORK_FAIL
FAIL_DATA:
        ld hl,ERR_DATA
NETWORK_FAIL:
        push hl
        ld a,$10
        ld ($1401),a            ; Close socket before reporting the failure.
        pop hl
        jp REPORT_FAIL
REPORT_FAIL:
        call EFPRINT

HALT:
        ; Return the lower 16 KiB to the normal Spectrum ROM/RAM map.
        xor a
        ld bc,$033B
        out (c),a
        ei
STOP:
        halt
        jr STOP

; Delay long enough for the emulator's once-per-frame W5100 service.
; Interrupts remain disabled because the Spectranet overlay is active.
WAIT_TICK:
        ld de,5000
WAIT_TICK_LOOP:
        dec de
        ld a,d
        or e
        jr nz,WAIT_TICK_LOOP
        ret

; Port #EF output. A zero-terminated string is sent byte by byte.
EFPRINT:
        ld a,(hl)
        or a
        ret z
        inc hl
        out ($EF),a
        jr EFPRINT

MSG:
        db 13,10,"PROJECT140 SPECTRANET TEST START",13,10,0
MSG_PAGE_A:
        db "PAGE A BUFFER MAP: OK",13,10,0
MSG_PAGE_B:
        db "PAGE B BUFFER MAP: OK",13,10,0
MSG_VERSION:
        db "W5100 VERSIONR 51: OK",13,10,0
MSG_COMMON:
        db "W5100 COMMON REGISTER R/W: OK",13,10,0
MSG_OPEN:
        db "W5100 TCP SOCKET OPEN / INIT: OK",13,10,0
MSG_TCP_SEND:
        db "W5100 TCP SEND PING: OK",13,10,0
MSG_TCP_RECV:
        db "W5100 TCP RECEIVE PONG: OK",13,10,0
MSG_CLOSE:
        db "W5100 TCP SOCKET CLOSE / CLOSED: OK",13,10,0
MSG_UDP_SEND:
        db "W5100 UDP SEND PING: OK",13,10,0
MSG_UDP_RECV:
        db "W5100 UDP RECEIVE PONG / HEADER: OK",13,10,0
MSG_UDP_CLOSE:
        db "W5100 UDP SOCKET CLOSE / CLOSED: OK",13,10,0
MSG_MULTI:
        db "W5100 TWO UDP SOCKETS / ISOLATED RX BUFFERS: OK",13,10,0
MSG_MULTI_CLOSE:
        db "W5100 TWO UDP SOCKETS CLOSE: OK",13,10,0
MSG_OK:
        db "W5100 HARDWARE SMOKE TEST: PASS",13,10,0

ERR_PAGE_A:
        db "FAIL: PAGE A BUFFER MAP",13,10,0
ERR_PAGE_B:
        db "FAIL: PAGE B BUFFER MAP",13,10,0
ERR_VERSION:
        db "FAIL: W5100 VERSIONR (EXPECTED 51)",13,10,0
ERR_COMMON:
        db "FAIL: W5100 COMMON REGISTER R/W",13,10,0
ERR_OPEN:
        db "FAIL: TCP SOCKET OPEN / INIT",13,10,0
ERR_CLOSE:
        db "FAIL: TCP SOCKET CLOSE / CLOSED",13,10,0
ERR_CONNECT:
        db "FAIL: TCP CONNECT TO 127.0.0.1:50001",13,10,0
ERR_SEND:
        db "FAIL: TCP SEND PING",13,10,0
ERR_RESPONSE:
        db "FAIL: TCP RESPONSE TIMEOUT",13,10,0
ERR_DATA:
        db "FAIL: TCP RESPONSE IS NOT PONG",13,10,0
ERR_UDP_OPEN:
        db "FAIL: UDP SOCKET OPEN",13,10,0
ERR_UDP_SEND:
        db "FAIL: UDP SEND PING",13,10,0
ERR_UDP_RESPONSE:
        db "FAIL: UDP RESPONSE TIMEOUT",13,10,0
ERR_UDP_HEADER:
        db "FAIL: UDP RX HEADER",13,10,0
ERR_UDP_DATA:
        db "FAIL: UDP RESPONSE IS NOT PONG",13,10,0
ERR_UDP_CLOSE:
        db "FAIL: UDP SOCKET CLOSE / CLOSED",13,10,0
ERR_MULTI_OPEN:
        db "FAIL: OPEN TWO UDP SOCKETS",13,10,0
ERR_MULTI_SEND:
        db "FAIL: SEND ON TWO UDP SOCKETS",13,10,0
ERR_MULTI_RX:
        db "FAIL: RECEIVE ON TWO UDP SOCKETS",13,10,0
ERR_MULTI_DATA:
        db "FAIL: UDP SOCKET BUFFER ISOLATION",13,10,0
ERR_MULTI_CLOSE:
        db "FAIL: CLOSE TWO UDP SOCKETS",13,10,0

ProgramEnd:
        ASSERT ProgramEnd <= $B000

; -------------------------------------------------------------------------
; TR-DOS BASIC autostart loader.
; Copied from the working Project138 loader:
;   - BASIC program is assembled at 6000h (not B000h)
;   - first line is CLEAR 32767 only
;   - lines 20 and 30 use the same tokenized numeric format
; -------------------------------------------------------------------------
        ORG     $6000
CLEAR       EQU $FD
LOAD        EQU $EF
CODE        EQU $AF
REM         EQU $EA
RANDOMIZE   EQU $F9
USR         EQU $C0

basic_loader:
        DB      0,10
        DW      l10_len
l10:    DB      CLEAR, "32767", $0E, $00, $00, $7F, $FF, $00, $0D
l10_len EQU     $-l10

        DB      0,20
        DW      l20_len
l20:    DB      RANDOMIZE, USR, "15619", $0E, $00, $00
        DW      15619
        DB      0, $3A, REM, $3A, "LOAD ", 34, "SPNETTST", 34, " CODE 32768", $0D
l20_len EQU     $-l20

        DB      0,30
        DW      l30_len
l30:    DB      RANDOMIZE, USR, "32768", $0E, $00, $00
        DW      32768
        DB      $0D
l30_len EQU     $-l30

        DB      $80
basic_loader_end:

        SAVETRD "SpectranetTest.TRD","boot.B",basic_loader,basic_loader_end-basic_loader,10
        SAVETRD "SpectranetTest.TRD","SPNETTST.C",$8000,ProgramEnd-$8000
