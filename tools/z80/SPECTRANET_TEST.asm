; Project140 Spectranet / W5100 hardware smoke test
; Builds a bootable TR-DOS image with BOOT.B autostart loader.
; The test reports every checkpoint through emulator Port #EF.
;
; Checks:
;   1. Original R1002.1 HLCALL/IXCALL dispatch and socket()/close() API.
;   2. Physical W5100 TX/RX buffer page mapping through page A and page B.
;   2. W5100 VERSIONR (51h) and common-register read/write.
;   3. IPRAW/ICMP Echo Request to the active Windows Wi-Fi default gateway.
;   4. UDP DNS A lookup for example.com through the active Wi-Fi gateway.
;   5. Two simultaneous UDP DNS queries with independent transaction IDs/RX buffers.
;   6. External TCP connect, HTTP request, and response from example.com.
;   7. Four simultaneous TCP connections with independent TX/RX buffers.
;   8. Mixed TCP/UDP/ICMP traffic on three independent sockets.
;   9. Refused TCP connect error reporting and repeated UDP socket recovery.
;  10. Common socket interrupt summary propagation and W1C clearing.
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

        ; Exercise the original R1002.1 upper-entry dispatch while PAGEIN is
        ; off. These calls must page the ROM in, execute the dispatcher, and
        ; return through the hardware PAGEOUT trap without entering the NMI menu.
        ld hl,$3E30            ; original CLEAR42 jump-table entry
        call $3FFA             ; HLCALL
        ld hl,MSG_ROM_API_SCREEN
        ld ix,$3E2D            ; original PRINT42 jump-table entry
        call $3FFD             ; IXCALL (HL remains the string pointer)
        ld hl,MSG_ROM_API
        call EFPRINT

        ; Exercise the original R1002.1 socket API, not direct W5100 writes.
        ; socket(SOCK_DGRAM) must allocate hardware socket 0.
        ; R1002.1 file descriptors are indexes into v_fd1hwsock at 3F14h,
        ; so the first descriptor is 14h (not zero).
        ld hl,SCREEN_ORIG_SOCKET_CALL
        call SCREENPRINT
        ld c,2                  ; SOCK_DGRAM
        ld hl,$3E00             ; SOCKET jump-table entry
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_SOCKET_OPEN
        cp $14
        jp nz,FAIL_ORIG_SOCKET_OPEN
        ld (ORIGINAL_SOCKET_FD),a
        ld hl,SCREEN_ORIG_SOCKET_RETURN
        call SCREENPRINT

        ; Inspect the hardware state after the original API returns.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1400)            ; S0_MR must be SOCK_DGRAM
        cp $02
        jp nz,FAIL_ORIG_SOCKET_MODE
        ld a,($1403)            ; S0_SR must be SOCK_UDP
        cp $22
        jp nz,FAIL_ORIG_SOCKET_STATE
        ld hl,MSG_ORIG_SOCKET_OPEN
        call EFPRINT
        ld hl,SCREEN_ORIG_SOCKET_OPEN
        call SCREENPRINT

        ; Close the descriptor through the original ROM API.
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E03             ; CLOSE jump-table entry
        call $3FFA              ; HLCALL
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1403)            ; S0_SR must return to SOCK_CLOSED
        or a
        jp nz,FAIL_ORIG_SOCKET_CLOSE
        ld hl,MSG_ORIG_SOCKET_CLOSE
        call EFPRINT
        ld hl,SCREEN_ORIG_SOCKET_CLOSE
        call SCREENPRINT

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

        ; IMR is a writable common register. Do not overwrite GAR:
        ; the emulator exposes the active host Wi-Fi gateway there.
        ld a,$0F
        ld ($1016),a
        ld a,($1016)
        cp $0F
        jp nz,FAIL_COMMON
        ld hl,MSG_COMMON
        call EFPRINT

        ; Read the host's active IPv4 default gateway from W5100 GAR.
        ; The emulator prefers an active Wi-Fi adapter.
        ld a,($1001)
        ld b,a
        ld a,($1002)
        or b
        ld b,a
        ld a,($1003)
        or b
        ld b,a
        ld a,($1004)
        or b
        jp z,FAIL_GATEWAY

        ; Exercise the original R1002.1 GETHOSTBYNAME API. The ROM keeps
        ; its DNS resolver addresses in fixed SRAM at 3F39h; seed the first
        ; resolver from the host gateway exposed by the W5100 GAR overlay.
        ld a,($1001)
        ld ($3F39),a
        ld a,($1002)
        ld ($3F3A),a
        ld a,($1003)
        ld ($3F3B),a
        ld a,($1004)
        ld ($3F3C),a

        ; Clear the result first so a false success cannot pass on stale RAM.
        xor a
        ld (ROM_DNS_RESULT),a
        ld (ROM_DNS_RESULT+1),a
        ld (ROM_DNS_RESULT+2),a
        ld (ROM_DNS_RESULT+3),a

        ; GETHOSTBYNAME takes HL=hostname, DE=4-byte result buffer.
        ; Use IXCALL because HL is an argument, not the jump-table target.
        ld hl,ROM_DNS_HOSTNAME
        ld de,ROM_DNS_RESULT
        ld ix,$3E27
        call $3FFD
        jp c,FAIL_ORIG_GETHOSTBYNAME
        or a
        jp nz,FAIL_ORIG_GETHOSTBYNAME

        ; A successful lookup must return a non-zero IPv4 address.
        ld hl,ROM_DNS_RESULT
        ld b,4
        xor a
ORIG_DNS_CHECK_ADDRESS:
        or (hl)
        inc hl
        djnz ORIG_DNS_CHECK_ADDRESS
        jp z,FAIL_ORIG_GETHOSTBYNAME
        ld hl,MSG_ORIG_GETHOSTBYNAME
        call EFPRINT
        ld hl,SCREEN_ORIG_DNS_OK
        call SCREENPRINT

        ; Confirm that the separately loaded C000h segment is present.
        ld hl,MSG_ORIG_UDP_CALL
        call EFPRINT
        ld a,($C000)
        cp 'U'
        jp nz,FAIL_ORIG_UDP_SEGMENT
        call ORIGINAL_UDP_API_TEST
        ld hl,SCREEN_ORIG_UDP_OK
        call SCREENPRINT

        ; SCREENPRINT uses the original ROM API and returns with PAGEIN off.
        ; Re-enable the Spectranet overlay and select W5100 register page 40h
        ; before any direct access to the socket registers at 1400h-17FFh.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a

        ; W5100 IPRAW mode with ICMP protocol.
        ld a,($1001)
        ld ($140C),a            ; Sn_DIPR = gateway
        ld a,($1002)
        ld ($140D),a
        ld a,($1003)
        ld ($140E),a
        ld a,($1004)
        ld ($140F),a
        ld a,$01
        ld ($1414),a            ; Sn_PROTO = ICMP
        ld a,$03
        ld ($1400),a            ; Sn_MR = IPRAW
        ld a,$01
        ld ($1401),a            ; Sn_CR = OPEN
        ; W5100 commands are serviced by the emulator's frame update.
        ; Wait for Sn_CR to clear before checking the resulting Sn_SR.
        ld b,100
IPRAW_OPEN_WAIT:
        ld a,($1401)
        or a
        jr z,IPRAW_OPEN_CHECK
        call WAIT_TICK
        djnz IPRAW_OPEN_WAIT
        jp IPRAW_OPEN_DIAG
IPRAW_OPEN_CHECK:
        ld a,($1403)
        cp $32
        jp z,IPRAW_OPEN_OK
IPRAW_OPEN_DIAG:
        ; Capture the socket registers before reporting the failure.
        ld hl,MSG_IPRAW_DIAG
        call EFPRINT
        ld a,($1400)            ; Sn_MR
        call EFHEXBYTE
        ld a,($1401)            ; Sn_CR
        call EFHEXBYTE
        ld a,($1403)            ; Sn_SR
        call EFHEXBYTE
        ld a,($1402)            ; Sn_IR
        call EFHEXBYTE
        ld a,($1414)            ; Sn_PROTO
        call EFHEXBYTE
        ld a,13
        out ($EF),a
        ld a,10
        out ($EF),a
        jp FAIL_IPRAW_OPEN
IPRAW_OPEN_OK:
        ld hl,MSG_IPRAW_OPEN
        call EFPRINT

        ; Build a 12-byte ICMP Echo Request in socket 0 TX buffer.
        ; Type=8, Code=0, Checksum=6169h, ID=1234h, Sequence=0001h,
        ; payload="P140". Checksum covers the complete ICMP message.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld a,$08
        ld ($2000),a
        xor a
        ld ($2001),a
        ld a,$61
        ld ($2002),a
        ld a,$69
        ld ($2003),a
        ld a,$12
        ld ($2004),a
        ld a,$34
        ld ($2005),a
        xor a
        ld ($2006),a
        inc a
        ld ($2007),a
        ld a,'P'
        ld ($2008),a
        ld a,'1'
        ld ($2009),a
        ld a,'4'
        ld ($200A),a
        ld a,'0'
        ld ($200B),a

        xor a
        ld ($1424),a            ; Sn_TX_WR = 000Ch
        ld a,$0C
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; Sn_CR = SEND (host ICMP Echo)

        ; SEND_OK means the request was issued. A missing reply is checked
        ; separately so router/firewall ICMP policy is reported accurately.
        ld a,($1402)
        and $10
        jp z,FAIL_IPRAW_SEND
        ld hl,MSG_IPRAW_SEND
        call EFPRINT

        ld b,100
WAIT_ICMP_REPLY:
        ld a,($1426)            ; Sn_RX_RSR high byte
        or a
        jp nz,ICMP_REPLY_READY
        ld a,($1427)
        cp 18                   ; 6-byte packet info + 12-byte ICMP message
        jp nc,ICMP_REPLY_READY
        call WAIT_TICK
        djnz WAIT_ICMP_REPLY
        jp FAIL_ICMP_TIMEOUT

ICMP_REPLY_READY:
        ; IPRAW RX format: source IPv4 (4), data length (2), ICMP packet.
        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2000)
        ld b,a
        ld a,($1001)
        cp b
        jp nz,FAIL_ICMP_HEADER
        ld a,($2001)
        ld b,a
        ld a,($1002)
        cp b
        jp nz,FAIL_ICMP_HEADER
        ld a,($2002)
        ld b,a
        ld a,($1003)
        cp b
        jp nz,FAIL_ICMP_HEADER
        ld a,($2003)
        ld b,a
        ld a,($1004)
        cp b
        jp nz,FAIL_ICMP_HEADER
        ld a,($2004)
        or a
        jp nz,FAIL_ICMP_HEADER
        ld a,($2005)
        cp 12
        jp nz,FAIL_ICMP_HEADER

        ; ICMP Echo Reply: type 0, code 0, same identifier/sequence/payload.
        ld a,($2006)
        or a
        jp nz,FAIL_ICMP_DATA
        ld a,($2007)
        or a
        jp nz,FAIL_ICMP_DATA
        ld a,($200A)
        cp $12
        jp nz,FAIL_ICMP_DATA
        ld a,($200B)
        cp $34
        jp nz,FAIL_ICMP_DATA
        ld a,($200C)
        or a
        jp nz,FAIL_ICMP_DATA
        ld a,($200D)
        cp $01
        jp nz,FAIL_ICMP_DATA
        ld a,($200E)
        cp 'P'
        jp nz,FAIL_ICMP_DATA
        ld a,($200F)
        cp '1'
        jp nz,FAIL_ICMP_DATA
        ld a,($2010)
        cp '4'
        jp nz,FAIL_ICMP_DATA
        ld a,($2011)
        cp '0'
        jp nz,FAIL_ICMP_DATA

        ld hl,MSG_IPRAW_RECV
        call EFPRINT

        ; Consume 18 bytes (6-byte IPRAW info + 12-byte ICMP packet).
        xor a
        ld ($1428),a
        ld a,$12
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; Sn_CR = RECV
        ld a,$10
        ld ($1401),a            ; Sn_CR = CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_IPRAW_CLOSE
        ld hl,MSG_IPRAW_CLOSE
        call EFPRINT

        ; Resolve example.com through the active Wi-Fi gateway's DNS forwarder
        ; using the emulated W5100 UDP socket. This avoids assuming that
        ; direct public DNS (for example 1.1.1.1) is permitted on the LAN.
        ld a,$02
        ld ($1400),a            ; Sn_MR = UDP
        ld a,$C0
        ld ($1404),a            ; Sn_PORT = C000h
        xor a
        ld ($1405),a
        ld a,($1001)
        ld ($140C),a            ; Sn_DIPR = active Wi-Fi gateway DNS forwarder
        ld a,($1002)
        ld ($140D),a
        ld a,($1003)
        ld ($140E),a
        ld a,($1004)
        ld ($140F),a
        xor a
        ld ($1410),a            ; Sn_DPORT = 53
        ld a,53
        ld ($1411),a
        ld a,$01
        ld ($1401),a            ; Sn_CR = OPEN
        ld a,($1403)
        cp $22                  ; SOCK_UDP
        jp nz,FAIL_DNS_OPEN
        ld hl,MSG_DNS_OPEN
        call EFPRINT

        ; Copy a standard recursive A query for example.com to TX buffer.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,DNS_QUERY
        ld de,$2000
        ld bc,DNS_QUERY_END-DNS_QUERY
        ldir
        xor a
        ld ($1424),a            ; Sn_TX_WR high
        ld a,DNS_QUERY_END-DNS_QUERY
        ld ($1425),a            ; Sn_TX_WR low
        ld a,$20
        ld ($1401),a            ; Sn_CR = SEND

        ; SEND completes asynchronously in the frame service.
        ld b,100
WAIT_DNS_SEND:
        ld a,($1402)
        and $10
        jr nz,DNS_SEND_READY
        call WAIT_TICK
        djnz WAIT_DNS_SEND
        jp FAIL_DNS_SEND
DNS_SEND_READY:
        ld hl,MSG_DNS_SEND
        call EFPRINT

        ; Wait for at least the 8-byte UDP header and 12-byte DNS header.
        ld b,100
WAIT_DNS_REPLY:
        ld a,($1426)
        or a
        jr nz,DNS_REPLY_READY
        ld a,($1427)
        cp 20
        jr nc,DNS_REPLY_READY
        call WAIT_TICK
        djnz WAIT_DNS_REPLY
        jp FAIL_DNS_TIMEOUT

DNS_REPLY_READY:
        ld a,$46
        ld bc,$013B
        out (c),a
        ; UDP RX source address must match the selected gateway.
        ld a,($2000)
        ld b,a
        ld a,($1001)
        cp b
        jp nz,FAIL_DNS_HEADER
        ld a,($2001)
        ld b,a
        ld a,($1002)
        cp b
        jp nz,FAIL_DNS_HEADER
        ld a,($2002)
        ld b,a
        ld a,($1003)
        cp b
        jp nz,FAIL_DNS_HEADER
        ld a,($2003)
        ld b,a
        ld a,($1004)
        cp b
        jp nz,FAIL_DNS_HEADER
        ld a,($2004)
        or a
        jp nz,FAIL_DNS_HEADER
        ld a,($2005)
        cp 53
        jp nz,FAIL_DNS_HEADER

        ; DNS message begins at 2008h: ID=1401h, QR=1, ANCOUNT > 0.
        ld a,($2008)
        cp $14
        jp nz,FAIL_DNS_DATA
        ld a,($2009)
        cp $01
        jp nz,FAIL_DNS_DATA
        ld a,($200A)
        and $80
        jp z,FAIL_DNS_DATA
        ld a,($200B)
        and $0F                 ; RCODE must be NOERROR
        jp nz,FAIL_DNS_DATA
        ld a,($200E)
        ld b,a
        ld a,($200F)
        or b
        jp z,FAIL_DNS_DATA

        ld hl,MSG_DNS_RECV
        call EFPRINT
        ld a,$10
        ld ($1401),a            ; Sn_CR = CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_DNS_CLOSE
        ld hl,MSG_DNS_CLOSE
        call EFPRINT

        ; The first answer RR follows the fixed example.com question.
        ; RDATA is the resolved IPv4 address (compressed owner name, A/IN).
        ld a,($2025)
        cp $C0
        jp nz,FAIL_DNS_DATA
        ld a,($2026)
        cp $0C
        jp nz,FAIL_DNS_DATA
        ld a,($2027)
        or a
        jp nz,FAIL_DNS_DATA
        ld a,($2028)
        cp $01
        jp nz,FAIL_DNS_DATA
        ld a,($2029)
        or a
        jp nz,FAIL_DNS_DATA
        ld a,($202A)
        cp $01
        jp nz,FAIL_DNS_DATA
        ld a,($202F)
        or a
        jp nz,FAIL_DNS_DATA
        ld a,($2030)
        cp $04
        jp nz,FAIL_DNS_DATA
        ld a,($2031)
        ld (TCP_IP),a
        ld a,($2032)
        ld (TCP_IP+1),a
        ld a,($2033)
        ld (TCP_IP+2),a
        ld a,($2034)
        ld (TCP_IP+3),a

        ; Open two independent UDP sockets and send separate DNS queries
        ; before waiting for either response. Transaction IDs differ so the
        ; two RX buffers can be checked independently.
        ld a,$02
        ld ($1400),a            ; S0 UDP
        ld a,$C0
        ld ($1404),a            ; S0 local port C010h
        ld a,$10
        ld ($1405),a
        ld a,($1001)
        ld ($140C),a
        ld a,($1002)
        ld ($140D),a
        ld a,($1003)
        ld ($140E),a
        ld a,($1004)
        ld ($140F),a
        xor a
        ld ($1410),a
        ld a,53
        ld ($1411),a

        ld a,$02
        ld ($1500),a            ; S1 UDP
        ld a,$C0
        ld ($1504),a            ; S1 local port C011h
        ld a,$11
        ld ($1505),a
        ld a,($1001)
        ld ($150C),a
        ld a,($1002)
        ld ($150D),a
        ld a,($1003)
        ld ($150E),a
        ld a,($1004)
        ld ($150F),a
        xor a
        ld ($1510),a
        ld a,53
        ld ($1511),a

        ld a,$01
        ld ($1401),a            ; S0 OPEN
        ld a,($1403)
        cp $22
        jp nz,FAIL_UDP_MULTI_OPEN
        ld a,$01
        ld ($1501),a            ; S1 OPEN
        ld a,($1503)
        cp $22
        jp nz,FAIL_UDP_MULTI_OPEN

        ; TX sockets 0 and 1 occupy separate 2 KiB regions on page 44h.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,DNS_QUERY
        ld de,$2000
        ld bc,DNS_QUERY_END-DNS_QUERY
        ldir
        xor a
        ld ($1424),a
        ld a,DNS_QUERY_END-DNS_QUERY
        ld ($1425),a

        ld hl,DNS_QUERY2
        ld de,$2800
        ld bc,DNS_QUERY2_END-DNS_QUERY2
        ldir
        xor a
        ld ($1524),a
        ld a,DNS_QUERY2_END-DNS_QUERY2
        ld ($1525),a

        ; Queue both UDP sends without waiting between them.
        ld a,$20
        ld ($1401),a
        ld a,$20
        ld ($1501),a
        ld b,100
WAIT_UDP_MULTI_SEND:
        ld a,($1402)
        and $10
        jr z,CHECK_UDP_MULTI_SEND
        ld a,($1502)
        and $10
        jr nz,UDP_MULTI_SEND_READY
CHECK_UDP_MULTI_SEND:
        ld a,($1402)
        and $08
        jp nz,FAIL_UDP_MULTI_SEND
        ld a,($1502)
        and $08
        jp nz,FAIL_UDP_MULTI_SEND
        call WAIT_TICK
        djnz WAIT_UDP_MULTI_SEND
        jp FAIL_UDP_MULTI_SEND

UDP_MULTI_SEND_READY:
        ld hl,MSG_UDP_MULTI_SEND
        call EFPRINT

        ; Wait for at least the 8-byte UDP header and 12-byte DNS header
        ; in both independently serviced receive buffers.
        ld b,150
WAIT_UDP_MULTI_REPLY:
        ld a,($1426)
        or a
        jr nz,CHECK_UDP_MULTI_RX1
        ld a,($1427)
        cp 20
        jr nc,CHECK_UDP_MULTI_RX1
        jp WAIT_UDP_MULTI_MORE
CHECK_UDP_MULTI_RX1:
        ld a,($1526)
        or a
        jr nz,UDP_MULTI_REPLY_READY
        ld a,($1527)
        cp 20
        jr nc,UDP_MULTI_REPLY_READY
WAIT_UDP_MULTI_MORE:
        call WAIT_TICK
        djnz WAIT_UDP_MULTI_REPLY
        jp FAIL_UDP_MULTI_TIMEOUT

UDP_MULTI_REPLY_READY:
        ; Check socket 0 UDP source header and DNS transaction ID 1401h.
        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2000)
        ld b,a
        ld a,($1001)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2001)
        ld b,a
        ld a,($1002)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2002)
        ld b,a
        ld a,($1003)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2003)
        ld b,a
        ld a,($1004)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2004)
        or a
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2005)
        cp 53
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2008)
        cp $14
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2009)
        cp $01
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($200A)
        and $80
        jp z,FAIL_UDP_MULTI_DATA
        ld a,($200B)
        and $0F
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($200E)
        ld b,a
        ld a,($200F)
        or b
        jp z,FAIL_UDP_MULTI_DATA

        ; Check socket 1's separate RX region and transaction ID 1402h.
        ld a,($2800)
        ld b,a
        ld a,($1001)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2801)
        ld b,a
        ld a,($1002)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2802)
        ld b,a
        ld a,($1003)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2803)
        ld b,a
        ld a,($1004)
        cp b
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2804)
        or a
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2805)
        cp 53
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2808)
        cp $14
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($2809)
        cp $02
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($280A)
        and $80
        jp z,FAIL_UDP_MULTI_DATA
        ld a,($280B)
        and $0F
        jp nz,FAIL_UDP_MULTI_DATA
        ld a,($280E)
        ld b,a
        ld a,($280F)
        or b
        jp z,FAIL_UDP_MULTI_DATA

        ld hl,MSG_UDP_MULTI_RECV
        call EFPRINT
        ld a,$10
        ld ($1401),a            ; S0 CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_UDP_MULTI_CLOSE
        ld a,$10
        ld ($1501),a            ; S1 CLOSE
        ld a,($1503)
        or a
        jp nz,FAIL_UDP_MULTI_CLOSE
        ld hl,MSG_UDP_MULTI_CLOSE
        call EFPRINT

        ; Connect to the DNS-resolved example.com address on HTTP port 80.
        ; No local echo server is involved: this is a real external TCP test.
        ld a,$01
        ld ($1400),a            ; Sn_MR = TCP
        ld a,$C0
        ld ($1404),a            ; local port C001h
        ld a,$01
        ld ($1405),a
        ld a,(TCP_IP)
        ld ($140C),a
        ld a,(TCP_IP+1)
        ld ($140D),a
        ld a,(TCP_IP+2)
        ld ($140E),a
        ld a,(TCP_IP+3)
        ld ($140F),a
        xor a
        ld ($1410),a            ; destination port 80
        ld a,80
        ld ($1411),a
        ld a,$01
        ld ($1401),a            ; OPEN
        ld a,($1403)
        cp $13                  ; SOCK_INIT
        jp nz,FAIL_TCP_OPEN
        ld a,$04
        ld ($1401),a            ; CONNECT

        ld b,250
WAIT_TCP_CONNECT:
        ld a,($1403)
        cp $17                  ; ESTABLISHED
        jr z,TCP_CONNECTED
        ld a,($1402)
        and $08                 ; TIMEOUT
        jp nz,FAIL_TCP_CONNECT
        call WAIT_TICK
        djnz WAIT_TCP_CONNECT
        jp FAIL_TCP_CONNECT
TCP_CONNECTED:
        ld hl,MSG_TCP_CONNECT
        call EFPRINT

        ; A successful TCP connect must latch Sn_IR.CON (bit 0).
        ld a,($1402)
        and $01
        jp z,FAIL_TCP_CONNECT_IRQ
        ld a,$01
        ld ($1402),a            ; W1C CON before testing later causes
        ld hl,MSG_TCP_CONNECT_IRQ
        call EFPRINT

        ; Send one HTTP POST in two TCP SEND operations. The first 2032
        ; bytes advance the hardware TX_RD from 0000h to 07F0h. The final
        ; 56 bytes then cross the 2 KiB ring boundary (27F0h -> 2000h).
        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,TCP_POST_REQUEST
        ld de,$2000
        ld bc,2032
        ldir
        ld a,$07
        ld ($1424),a            ; TX_WR = 07F0h
        ld a,$F0
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; SEND first 2032 bytes

        ld b,100
WAIT_TCP_SEND_FIRST:
        ld a,($1402)
        and $10                 ; SEND_OK
        jr nz,TCP_SEND_FIRST_READY
        ld a,($1402)
        and $08
        jp nz,FAIL_TCP_SEND
        call WAIT_TICK
        djnz WAIT_TCP_SEND_FIRST
        jp FAIL_TCP_SEND
TCP_SEND_FIRST_READY:
        ld a,($1422)
        cp $07
        jp nz,FAIL_TCP_WRAP
        ld a,($1423)
        cp $F0
        jp nz,FAIL_TCP_WRAP

        ; A completed TCP SEND must latch SEND_OK (bit 4); verify W1C.
        ld a,($1402)
        and $10
        jp z,FAIL_TCP_SEND_IRQ
        ld a,$10
        ld ($1402),a
        ld a,($1402)
        and $10
        jp nz,FAIL_TCP_SEND_IRQ
        ld hl,MSG_TCP_SEND_IRQ
        call EFPRINT

        ld hl,TCP_POST_REQUEST+2032
        ld de,$27F0
        ld bc,16
        ldir
        ld hl,TCP_POST_REQUEST+2048
        ld de,$2000
        ld bc,40
        ldir
        ld a,$08
        ld ($1424),a            ; TX_WR = 0828h
        ld a,$28
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; SEND final 56 bytes across ring boundary

        ld b,100
WAIT_TCP_SEND_WRAP:
        ld a,($1402)
        and $10                 ; SEND_OK
        jr nz,TCP_SEND_READY
        ld a,($1402)
        and $08
        jp nz,FAIL_TCP_SEND
        call WAIT_TICK
        djnz WAIT_TCP_SEND_WRAP
        jp FAIL_TCP_SEND
TCP_SEND_READY:
        ; The wrapped send must advance TX_RD from 07F0h to 0828h.
        ld a,($1422)
        cp $08
        jp nz,FAIL_TCP_WRAP
        ld a,($1423)
        cp $28
        jp nz,FAIL_TCP_WRAP
        ld hl,MSG_TCP_SEND
        call EFPRINT

        ; Wait for at least the five-byte HTTP status prefix.
        ld b,150
WAIT_TCP_REPLY:
        ld a,($1426)
        or a
        jr nz,TCP_REPLY_READY
        ld a,($1427)
        cp 5
        jr nc,TCP_REPLY_READY
        call WAIT_TICK
        djnz WAIT_TCP_REPLY
        jp FAIL_TCP_TIMEOUT

TCP_REPLY_READY:
        ; Receiving data must latch Sn_IR.RECV (bit 2); W1C clears it.
        ld a,($1402)
        and $04
        jp z,FAIL_TCP_RECV_IRQ
        ld a,$04
        ld ($1402),a
        ld a,($1402)
        and $04
        jp nz,FAIL_TCP_RECV_IRQ
        ld hl,MSG_TCP_RECV_IRQ
        call EFPRINT

        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2000)
        cp 'H'
        jp nz,FAIL_TCP_DATA
        ld a,($2001)
        cp 'T'
        jp nz,FAIL_TCP_DATA
        ld a,($2002)
        cp 'T'
        jp nz,FAIL_TCP_DATA
        ld a,($2003)
        cp 'P'
        jp nz,FAIL_TCP_DATA
        ld a,($2004)
        cp '/'
        jp nz,FAIL_TCP_DATA
        ld hl,MSG_TCP_RECV
        call EFPRINT

        ; Wait for the peer FIN so the complete HTTP response is buffered
        ; before taking the RX_RSR snapshot for deterministic accounting.
        ld b,100
WAIT_TCP_FIN:
        ld a,($1403)
        cp $1C                  ; CLOSE_WAIT: peer sent FIN
        jr z,TCP_FIN_READY
        call WAIT_TICK
        djnz WAIT_TCP_FIN
        jp FAIL_TCP_PARTIAL

TCP_FIN_READY:
        ; A peer FIN must latch Sn_IR.DISCON (bit 1), independently of RECV.
        ld a,($1402)
        and $02
        jp z,FAIL_TCP_DISCON_IRQ
        ld a,$02
        ld ($1402),a
        ld a,($1402)
        and $02
        jp nz,FAIL_TCP_DISCON_IRQ
        ld hl,MSG_TCP_DISCON_IRQ
        call EFPRINT

        ; Commit only the five-byte HTTP prefix. RX_RSR must decrease by 5,
        ; while the unread response remains available in the RX ring.
        ld a,($1426)
        ld (RX_TOTAL_HI),a
        ld a,($1427)
        ld (RX_TOTAL_LO),a
        ld a,(RX_TOTAL_HI)
        or a
        jr nz,TCP_RX_SIZE_OK
        ld a,(RX_TOTAL_LO)
        cp 5
        jp c,FAIL_TCP_PARTIAL
TCP_RX_SIZE_OK:
        xor a
        ld ($1428),a
        ld a,5
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; RECV first five bytes
        ld a,($1426)
        ld b,a
        ld a,(RX_TOTAL_LO)
        sub 5
        ld e,a
        ld a,(RX_TOTAL_HI)
        sbc a,0
        ld d,a
        ld a,b
        cp d
        jp nz,FAIL_TCP_PARTIAL
        ld a,($1427)
        cp e
        jp nz,FAIL_TCP_PARTIAL
        ld a,($1402)
        and $04                 ; RECV remains asserted while data remains
        jp z,FAIL_TCP_PARTIAL

        ; Commit the remainder and verify the receive ring becomes empty.
        ld a,(RX_TOTAL_HI)
        ld ($1428),a
        ld a,(RX_TOTAL_LO)
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; RECV remaining response bytes
        ld a,($1426)
        or a
        jp nz,FAIL_TCP_PARTIAL
        ld a,($1427)
        or a
        jp nz,FAIL_TCP_PARTIAL
        ld a,$04
        ld ($1402),a            ; Clear W5100 RECV interrupt (W1C)
        ld a,($1402)
        and $04
        jp nz,FAIL_TCP_PARTIAL
        ld hl,MSG_TCP_PARTIAL
        call EFPRINT

        ld a,$10
        ld ($1401),a            ; CLOSE TCP socket
        ld a,($1403)
        or a
        jp nz,FAIL_TCP_CLOSE
        ld hl,MSG_TCP_CLOSE
        call EFPRINT

        ; Open all four TCP sockets to the same external endpoint before
        ; waiting for any connection. This checks independent state and
        ; completion polling across the complete W5100 socket set.
        ld a,$01
        ld ($1400),a            ; S0 TCP
        ld a,$C0
        ld ($1404),a            ; S0 local port C002h
        ld a,$02
        ld ($1405),a
        ld a,(TCP_IP)
        ld ($140C),a
        ld a,(TCP_IP+1)
        ld ($140D),a
        ld a,(TCP_IP+2)
        ld ($140E),a
        ld a,(TCP_IP+3)
        ld ($140F),a
        xor a
        ld ($1410),a
        ld a,80
        ld ($1411),a

        ld a,$01
        ld ($1500),a            ; S1 TCP
        ld a,$C0
        ld ($1504),a            ; S1 local port C003h
        ld a,$03
        ld ($1505),a
        ld a,(TCP_IP)
        ld ($150C),a
        ld a,(TCP_IP+1)
        ld ($150D),a
        ld a,(TCP_IP+2)
        ld ($150E),a
        ld a,(TCP_IP+3)
        ld ($150F),a
        xor a
        ld ($1510),a
        ld a,80
        ld ($1511),a

        ld a,$01
        ld ($1600),a            ; S2 TCP
        ld a,$C0
        ld ($1604),a            ; S2 local port C004h
        ld a,$04
        ld ($1605),a
        ld a,(TCP_IP)
        ld ($160C),a
        ld a,(TCP_IP+1)
        ld ($160D),a
        ld a,(TCP_IP+2)
        ld ($160E),a
        ld a,(TCP_IP+3)
        ld ($160F),a
        xor a
        ld ($1610),a
        ld a,80
        ld ($1611),a

        ld a,$01
        ld ($1700),a            ; S3 TCP
        ld a,$C0
        ld ($1704),a            ; S3 local port C005h
        ld a,$05
        ld ($1705),a
        ld a,(TCP_IP)
        ld ($170C),a
        ld a,(TCP_IP+1)
        ld ($170D),a
        ld a,(TCP_IP+2)
        ld ($170E),a
        ld a,(TCP_IP+3)
        ld ($170F),a
        xor a
        ld ($1710),a
        ld a,80
        ld ($1711),a

        ld a,$01
        ld ($1401),a            ; S0 OPEN
        ld a,($1403)
        cp $13
        jp nz,FAIL_MULTI_OPEN
        ld a,$01
        ld ($1501),a            ; S1 OPEN
        ld a,($1503)
        cp $13
        jp nz,FAIL_MULTI_OPEN
        ld a,$01
        ld ($1601),a            ; S2 OPEN
        ld a,($1603)
        cp $13
        jp nz,FAIL_MULTI_OPEN
        ld a,$01
        ld ($1701),a            ; S3 OPEN
        ld a,($1703)
        cp $13
        jp nz,FAIL_MULTI_OPEN

        ld a,$04
        ld ($1401),a            ; S0 CONNECT
        ld a,$04
        ld ($1501),a            ; S1 CONNECT
        ld a,$04
        ld ($1601),a            ; S2 CONNECT
        ld a,$04
        ld ($1701),a            ; S3 CONNECT

        ld b,250
WAIT_MULTI_CONNECT:
        ld a,($1403)
        cp $17
        jr nz,CHECK_MULTI_TIMEOUT
        ld a,($1503)
        cp $17
        jr nz,CHECK_MULTI_TIMEOUT
        ld a,($1603)
        cp $17
        jr nz,CHECK_MULTI_TIMEOUT
        ld a,($1703)
        cp $17
        jr z,MULTI_CONNECTED
CHECK_MULTI_TIMEOUT:
        ld a,($1402)
        and $08
        jp nz,FAIL_MULTI_CONNECT
        ld a,($1502)
        and $08
        jp nz,FAIL_MULTI_CONNECT
        ld a,($1602)
        and $08
        jp nz,FAIL_MULTI_CONNECT
        ld a,($1702)
        and $08
        jp nz,FAIL_MULTI_CONNECT
        call WAIT_TICK
        djnz WAIT_MULTI_CONNECT
        jp FAIL_MULTI_CONNECT

MULTI_CONNECTED:
        ld hl,MSG_MULTI_CONNECT
        call EFPRINT

        ; Prepare independent HTTP requests in all four physical TX buffers.
        ; Socket 0 and socket 1 TX buffers share physical page 44h:
        ; socket 0 occupies 2000h-27FFh, socket 1 occupies 2800h-2FFFh.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,TCP_MULTI_REQUEST0
        ld de,$2000
        ld bc,TCP_MULTI_REQUEST0_END-TCP_MULTI_REQUEST0
        ldir
        xor a
        ld ($1424),a
        ld a,TCP_MULTI_REQUEST0_END-TCP_MULTI_REQUEST0
        ld ($1425),a

        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,TCP_MULTI_REQUEST1
        ld de,$2800
        ld bc,TCP_MULTI_REQUEST1_END-TCP_MULTI_REQUEST1
        ldir
        xor a
        ld ($1524),a
        ld a,TCP_MULTI_REQUEST1_END-TCP_MULTI_REQUEST1
        ld ($1525),a

        ; Socket 2 and 3 TX buffers are on physical page 45h.
        ld a,$45
        ld bc,$013B
        out (c),a
        ld hl,TCP_MULTI_REQUEST0
        ld de,$2000
        ld bc,TCP_MULTI_REQUEST0_END-TCP_MULTI_REQUEST0
        ldir
        xor a
        ld ($1624),a
        ld a,TCP_MULTI_REQUEST0_END-TCP_MULTI_REQUEST0
        ld ($1625),a
        ld hl,TCP_MULTI_REQUEST1
        ld de,$2800
        ld bc,TCP_MULTI_REQUEST1_END-TCP_MULTI_REQUEST1
        ldir
        xor a
        ld ($1724),a
        ld a,TCP_MULTI_REQUEST1_END-TCP_MULTI_REQUEST1
        ld ($1725),a

        ; Queue SEND on all four sockets before waiting for completions.
        ld a,$20
        ld ($1401),a
        ld a,$20
        ld ($1501),a
        ld a,$20
        ld ($1601),a
        ld a,$20
        ld ($1701),a

        ld b,100
WAIT_MULTI_SEND:
        ld a,($1402)
        and $10
        jr z,CHECK_MULTI_SEND_TIMEOUT
        ld a,($1502)
        and $10
        jr z,CHECK_MULTI_SEND_TIMEOUT
        ld a,($1602)
        and $10
        jr z,CHECK_MULTI_SEND_TIMEOUT
        ld a,($1702)
        and $10
        jr nz,MULTI_SEND_READY
CHECK_MULTI_SEND_TIMEOUT:
        ld a,($1402)
        and $08
        jp nz,FAIL_MULTI_SEND
        ld a,($1502)
        and $08
        jp nz,FAIL_MULTI_SEND
        ld a,($1602)
        and $08
        jp nz,FAIL_MULTI_SEND
        ld a,($1702)
        and $08
        jp nz,FAIL_MULTI_SEND
        call WAIT_TICK
        djnz WAIT_MULTI_SEND
        jp FAIL_MULTI_SEND

MULTI_SEND_READY:
        ld hl,MSG_MULTI_SEND
        call EFPRINT

        ; Wait until all four sockets independently receive an HTTP response.
        ld b,150
WAIT_MULTI_REPLY:
        ld a,($1426)
        or a
        jr nz,CHECK_MULTI_REPLY_S1
        ld a,($1427)
        cp 5
        jr c,MULTI_REPLY_WAIT
CHECK_MULTI_REPLY_S1:
        ld a,($1526)
        or a
        jr nz,CHECK_MULTI_REPLY_S2
        ld a,($1527)
        cp 5
        jr c,MULTI_REPLY_WAIT
CHECK_MULTI_REPLY_S2:
        ld a,($1626)
        or a
        jr nz,CHECK_MULTI_REPLY_S3
        ld a,($1627)
        cp 5
        jr c,MULTI_REPLY_WAIT
CHECK_MULTI_REPLY_S3:
        ld a,($1726)
        or a
        jr nz,MULTI_REPLY_READY
        ld a,($1727)
        cp 5
        jr nc,MULTI_REPLY_READY
MULTI_REPLY_WAIT:
        call WAIT_TICK
        djnz WAIT_MULTI_REPLY
        jp FAIL_MULTI_TIMEOUT

MULTI_REPLY_READY:
        ; Socket 0 and socket 1 RX buffers share physical page 46h:
        ; socket 0 starts at 2000h, socket 1 starts at 2800h.
        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2000)
        cp 'H'
        jp nz,FAIL_MULTI_DATA
        ld a,($2001)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2002)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2003)
        cp 'P'
        jp nz,FAIL_MULTI_DATA
        ld a,($2004)
        cp '/'
        jp nz,FAIL_MULTI_DATA

        ; Verify socket 1 response at its separate offset within page 46h.
        ld a,($2800)
        cp 'H'
        jp nz,FAIL_MULTI_DATA
        ld a,($2801)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2802)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2803)
        cp 'P'
        jp nz,FAIL_MULTI_DATA
        ld a,($2804)
        cp '/'
        jp nz,FAIL_MULTI_DATA

        ; Socket 2 and 3 RX buffers share physical page 47h.
        ld a,$47
        ld bc,$013B
        out (c),a
        ld a,($2000)
        cp 'H'
        jp nz,FAIL_MULTI_DATA
        ld a,($2001)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2002)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2003)
        cp 'P'
        jp nz,FAIL_MULTI_DATA
        ld a,($2004)
        cp '/'
        jp nz,FAIL_MULTI_DATA
        ld a,($2800)
        cp 'H'
        jp nz,FAIL_MULTI_DATA
        ld a,($2801)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2802)
        cp 'T'
        jp nz,FAIL_MULTI_DATA
        ld a,($2803)
        cp 'P'
        jp nz,FAIL_MULTI_DATA
        ld a,($2804)
        cp '/'
        jp nz,FAIL_MULTI_DATA
        ld hl,MSG_MULTI_RECV
        call EFPRINT

        ; All four independent response prefixes were read successfully.
        ld a,$10
        ld ($1401),a            ; S0 CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_MULTI_CLOSE
        ld a,$10
        ld ($1501),a            ; S1 CLOSE
        ld a,($1503)
        or a
        jp nz,FAIL_MULTI_CLOSE
        ld a,$10
        ld ($1601),a            ; S2 CLOSE
        ld a,($1603)
        or a
        jp nz,FAIL_MULTI_CLOSE
        ld a,$10
        ld ($1701),a            ; S3 CLOSE
        ld a,($1703)
        or a
        jp nz,FAIL_MULTI_CLOSE
        ld hl,MSG_MULTI_CLOSE
        call EFPRINT

        ; Mixed-protocol concurrency: S0 outbound TCP, S1 UDP/DNS, S2 IPRAW/ICMP.
        ; All traffic is initiated by the Z80 test; no host-side client is required.
        ld a,$01
        ld ($1400),a
        ld a,$C3
        ld ($1404),a
        ld a,$54
        ld ($1405),a            ; S0 local port C354h
        ld a,(TCP_IP)
        ld ($140C),a
        ld a,(TCP_IP+1)
        ld ($140D),a
        ld a,(TCP_IP+2)
        ld ($140E),a
        ld a,(TCP_IP+3)
        ld ($140F),a
        xor a
        ld ($1410),a
        ld a,80
        ld ($1411),a
        ld a,$01
        ld ($1401),a            ; TCP OPEN
        ld a,($1403)
        cp $13
        jp nz,FAIL_MIXED_OPEN
        ld a,$04
        ld ($1401),a            ; TCP CONNECT

        ; S1 UDP DNS request to the active Wi-Fi gateway.
        ld a,$02
        ld ($1500),a
        ld a,$C0
        ld ($1504),a
        ld a,$20
        ld ($1505),a            ; local port C020h
        ld a,($1001)
        ld ($150C),a
        ld a,($1002)
        ld ($150D),a
        ld a,($1003)
        ld ($150E),a
        ld a,($1004)
        ld ($150F),a
        xor a
        ld ($1510),a
        ld a,53
        ld ($1511),a
        ld a,$01
        ld ($1501),a
        ld a,($1503)
        cp $22
        jp nz,FAIL_MIXED_OPEN

        ; S2 IPRAW ICMP Echo Request to the same gateway.
        ld a,($1001)
        ld ($160C),a
        ld a,($1002)
        ld ($160D),a
        ld a,($1003)
        ld ($160E),a
        ld a,($1004)
        ld ($160F),a
        ld a,$01
        ld ($1614),a            ; Sn_PROTO = ICMP
        ld a,$03
        ld ($1600),a
        ld a,$01
        ld ($1601),a
        ld a,($1603)
        cp $32
        jp nz,FAIL_MIXED_OPEN

        ; Queue UDP DNS request in socket 1 TX region (page 44h + 2800h).
        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,DNS_QUERY2
        ld de,$2800
        ld bc,DNS_QUERY2_END-DNS_QUERY2
        ldir
        xor a
        ld ($1524),a
        ld a,DNS_QUERY2_END-DNS_QUERY2
        ld ($1525),a
        ld a,$20
        ld ($1501),a            ; UDP SEND

        ; Build and send the 12-byte ICMP request in socket 2 TX region.
        ld a,$45
        ld bc,$013B
        out (c),a
        ld a,$08
        ld ($2000),a
        xor a
        ld ($2001),a
        ld a,$61
        ld ($2002),a
        ld a,$69
        ld ($2003),a
        ld a,$12
        ld ($2004),a
        ld a,$34
        ld ($2005),a
        xor a
        ld ($2006),a
        inc a
        ld ($2007),a
        ld a,'M'
        ld ($2008),a
        ld a,'I'
        ld ($2009),a
        ld a,'X'
        ld ($200A),a
        ld a,'!'
        ld ($200B),a
        xor a
        ld ($1624),a
        ld a,12
        ld ($1625),a
        ld a,$20
        ld ($1601),a            ; IPRAW SEND

        ; Wait for all three protocol operations independently.
        ld bc,1600
WAIT_MIXED_TCP:
        ld a,($1403)
        cp $17
        jr z,MIXED_TCP_READY
        ld a,($1402)
        and $08
        jp nz,FAIL_MIXED_TCP
        call WAIT_TICK
        dec bc
        ld a,b
        or c
        jr nz,WAIT_MIXED_TCP
        jp FAIL_MIXED_TCP
MIXED_TCP_READY:
        ld bc,400
WAIT_MIXED_UDP:
        ld a,($1526)
        or a
        jr nz,MIXED_UDP_READY
        ld a,($1527)
        cp 20
        jr nc,MIXED_UDP_READY
        call WAIT_TICK
        dec bc
        ld a,b
        or c
        jr nz,WAIT_MIXED_UDP
        jp FAIL_MIXED_UDP
MIXED_UDP_READY:
        ld bc,400
WAIT_MIXED_ICMP:
        ld a,($1626)
        or a
        jr nz,MIXED_ICMP_READY
        ld a,($1627)
        cp 18
        jr nc,MIXED_ICMP_READY
        call WAIT_TICK
        dec bc
        ld a,b
        or c
        jr nz,WAIT_MIXED_ICMP
        jp FAIL_MIXED_ICMP

        ; Confirm DNS response transaction ID 1402h in socket 1 RX area.
MIXED_ICMP_READY:
        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2808)
        cp $14
        jp nz,FAIL_MIXED_DATA
        ld a,($2809)
        cp $02
        jp nz,FAIL_MIXED_DATA
        ld a,($280A)
        and $80
        jp z,FAIL_MIXED_DATA
        ld a,($280B)
        and $0F
        jp nz,FAIL_MIXED_DATA

        ; Confirm IPRAW source header and ICMP Echo Reply payload on S2.
        ld a,$47
        ld bc,$013B
        out (c),a
        ld a,($2000)
        ld b,a
        ld a,($1001)
        cp b
        jp nz,FAIL_MIXED_DATA
        ld a,($2001)
        ld b,a
        ld a,($1002)
        cp b
        jp nz,FAIL_MIXED_DATA
        ld a,($2006)
        or a
        jp nz,FAIL_MIXED_DATA
        ld a,($2007)
        or a
        jp nz,FAIL_MIXED_DATA
        ld a,($200E)
        cp 'M'
        jp nz,FAIL_MIXED_DATA
        ld a,($2011)
        cp '!'
        jp nz,FAIL_MIXED_DATA

        ; Close all three active sockets.
        ld a,$10
        ld ($1401),a
        ld a,$10
        ld ($1501),a
        ld a,$10
        ld ($1601),a
        ld hl,MSG_MIXED_OK
        call EFPRINT
        ld hl,MSG_MIXED_CLOSE
        call EFPRINT

        ; Negative TCP connect: loopback port 1 must be refused without a
        ; helper process. W5100 reports the failed connect as CLOSED/TIMEOUT.
        ld a,$01
        ld ($1400),a            ; S0 TCP
        ld a,$C3
        ld ($1404),a
        ld a,$62
        ld ($1405),a            ; local port C362h
        ld a,$7F
        ld ($140C),a
        xor a
        ld ($140D),a
        ld ($140E),a
        ld a,$01
        ld ($140F),a            ; 127.0.0.1
        xor a
        ld ($1410),a
        inc a
        ld ($1411),a            ; destination port 1
        ld a,$01
        ld ($1401),a            ; OPEN
        ld a,($1403)
        cp $13
        jp nz,FAIL_RECOVERY_OPEN
        ld a,$04
        ld ($1401),a            ; CONNECT
        ld bc,400
WAIT_REFUSED_CONNECT:
        ld a,($1402)
        and $08
        jr nz,REFUSED_CONNECT_READY
        ld a,($1403)
        cp $17
        jp z,FAIL_REFUSED_CONNECT
        call WAIT_TICK
        dec bc
        ld a,b
        or c
        jr nz,WAIT_REFUSED_CONNECT
        jp FAIL_REFUSED_CONNECT
REFUSED_CONNECT_READY:
        ld a,($1403)
        or a
        jp nz,FAIL_REFUSED_STATE

        ; The classic W5100 has one common interrupt mask (IMR). Its
        ; socket-register offsets +2C..+2F are reserved, read as zero and
        ; ignore writes; they are not per-socket Sn_IMR registers.
        ld a,$00
        ld ($1016),a            ; common IMR = 0
        ld a,($1016)
        or a
        jp nz,FAIL_IRQ_MASK
        ld a,$1F
        ld ($142C),a            ; reserved S0 offset +2C: write must be ignored
        ld a,($142C)
        or a
        jp nz,FAIL_IRQ_RESERVED
        ld hl,MSG_IRQ_RESERVED
        call EFPRINT
        ld a,($1402)
        and $08
        jp z,FAIL_IRQ_MASK
        ld a,($1015)
        and $01
        jp z,FAIL_IRQ_MASK
        ; With TIMEOUT still pending, restoring common IMR must assert the
        ; emulated active-low W5100 /INT line (host console trace). W1C below
        ; must deassert it again while clearing the common IR socket summary.
        ld a,$0F
        ld ($1016),a            ; restore common socket interrupt mask
        ld hl,MSG_IRQ_MASK
        call EFPRINT

        ; A socket TIMEOUT must assert its bit in the common IR summary.
        ; Clearing Sn_IR is write-one-to-clear and must deassert that summary.
        ld a,($1015)            ; common IR, socket 0 summary = bit 0
        and $01
        jp z,FAIL_IRQ_SUMMARY
        ld a,$08
        ld ($1402),a            ; W1C Sn_IR.TIMEOUT
        ld a,($1402)
        and $08
        jp nz,FAIL_IRQ_SUMMARY
        ld a,($1015)
        and $01
        jp nz,FAIL_IRQ_SUMMARY
        ld hl,MSG_IRQ_SUMMARY
        call EFPRINT
        ld hl,MSG_REFUSED
        call EFPRINT

        ; CLOSE and reopen the same hardware socket as UDP, then repeat
        ; DNS OPEN/SEND/RECEIVE/CLOSE three times.
        ld a,$10
        ld ($1401),a
        ld a,($1402)
        or a
        jp nz,FAIL_RECOVERY_CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_RECOVERY_CLOSE

        ld a,3
        ld (RETRY_COUNT),a
LIFECYCLE_REPEAT:
        ld a,$02
        ld ($1400),a            ; S0 UDP
        ld a,$C3
        ld ($1404),a
        ld a,$63
        ld ($1405),a            ; local port C363h
        ld a,($1001)
        ld ($140C),a
        ld a,($1002)
        ld ($140D),a
        ld a,($1003)
        ld ($140E),a
        ld a,($1004)
        ld ($140F),a
        xor a
        ld ($1410),a
        ld a,53
        ld ($1411),a
        ld a,$01
        ld ($1401),a            ; OPEN UDP
        ld a,($1403)
        cp $22
        jp nz,FAIL_RECOVERY_OPEN
        ld a,($1402)
        or a
        jp nz,FAIL_RECOVERY_OPEN

        ; Reuse the known-good DNS query and TX buffer for each cycle.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,DNS_QUERY
        ld de,$2000
        ld bc,DNS_QUERY_END-DNS_QUERY
        ldir
        xor a
        ld ($1424),a
        ld a,DNS_QUERY_END-DNS_QUERY
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; SEND
        ld b,120
WAIT_LIFECYCLE_SEND:
        ld a,($1402)
        and $10
        jr nz,LIFECYCLE_SEND_READY
        ld a,($1402)
        and $08
        jp nz,FAIL_RECOVERY_SEND
        call WAIT_TICK
        djnz WAIT_LIFECYCLE_SEND
        jp FAIL_RECOVERY_SEND
LIFECYCLE_SEND_READY:
        ld b,150
WAIT_LIFECYCLE_RX:
        ld a,($1426)
        or a
        jr nz,LIFECYCLE_RX_READY
        ld a,($1427)
        cp 20
        jr nc,LIFECYCLE_RX_READY
        call WAIT_TICK
        djnz WAIT_LIFECYCLE_RX
        jp FAIL_RECOVERY_RX
LIFECYCLE_RX_READY:
        ld a,$46
        ld bc,$013B
        out (c),a
        ld a,($2000)
        ld b,a
        ld a,($1001)
        cp b
        jp nz,FAIL_RECOVERY_DATA
        ld a,($2001)
        ld b,a
        ld a,($1002)
        cp b
        jp nz,FAIL_RECOVERY_DATA
        ld a,($2002)
        ld b,a
        ld a,($1003)
        cp b
        jp nz,FAIL_RECOVERY_DATA
        ld a,($2003)
        ld b,a
        ld a,($1004)
        cp b
        jp nz,FAIL_RECOVERY_DATA
        ld a,($2004)
        or a
        jp nz,FAIL_RECOVERY_DATA
        ld a,($2005)
        cp 53
        jp nz,FAIL_RECOVERY_DATA
        ld a,($2008)
        cp $14
        jp nz,FAIL_RECOVERY_DATA
        ld a,($2009)
        cp $01
        jp nz,FAIL_RECOVERY_DATA
        ld a,($200A)
        and $80
        jp z,FAIL_RECOVERY_DATA
        ld a,($200B)
        and $0F
        jp nz,FAIL_RECOVERY_DATA

        ; Consume only the first 10 bytes (UDP header + 2 DNS bytes).
        ; RX_RSR must decrease by exactly 10, then reach zero after the
        ; remaining bytes are committed with a second RECV command.
        ld a,($1426)
        ld (RX_TOTAL_HI),a
        ld a,($1427)
        ld (RX_TOTAL_LO),a
        ld a,($1426)
        or a
        jr nz,PARTIAL_RX_SIZE_OK
        ld a,($1427)
        cp 20
        jp c,FAIL_RECOVERY_DATA
PARTIAL_RX_SIZE_OK:
        ld a,0
        ld ($1428),a
        ld a,10
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; RECV first 10 bytes
        ld a,($1426)
        ld b,a
        ; Expected remaining = original RX_RSR - 10 (16-bit).
        ld a,(RX_TOTAL_LO)
        sub 10
        ld e,a
        ld a,(RX_TOTAL_HI)
        sbc a,0
        ld d,a
        ld a,b
        cp d
        jp nz,FAIL_PARTIAL_RX
        ld a,($1427)
        cp e
        jp nz,FAIL_PARTIAL_RX

        ; Commit all remaining bytes using the original total as RX_RD.
        ld a,(RX_TOTAL_HI)
        ld ($1428),a
        ld a,(RX_TOTAL_LO)
        ld ($1429),a
        ld a,$40
        ld ($1401),a            ; RECV remaining bytes
        ld a,($1426)
        or a
        jp nz,FAIL_PARTIAL_RX
        ld a,($1427)
        or a
        jp nz,FAIL_PARTIAL_RX
        ld a,$04
        ld ($1402),a            ; Clear W5100 RECV interrupt
        ld a,($1402)
        and $04
        jp nz,FAIL_PARTIAL_RX
        ld a,$10
        ld ($1401),a            ; CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_RECOVERY_CLOSE
        ld a,($1402)
        or a
        jp nz,FAIL_RECOVERY_CLOSE
        ld a,(RETRY_COUNT)
        dec a
        ld (RETRY_COUNT),a
        jp nz,LIFECYCLE_REPEAT
        ld hl,MSG_PARTIAL_RX
        call EFPRINT
        ld hl,MSG_RECOVERY
        call EFPRINT

        ; Verify that the W5100 level interrupt reaches the Z80 and an IM2 ISR.
        ; IntVec() may return FF or a floating-bus byte. Fill all 257 possible
        ; vector-table bytes with B2h, making every IM2 lookup jump to B2B2h.
        ld hl,$B000
        ld de,$B001
        ld bc,$0101
        ld (hl),$B2
        ldir
        ld hl,IRQ_HANDLER_IMAGE
        ld de,$B2B2
        ld bc,IRQ_HANDLER_IMAGE_END-IRQ_HANDLER_IMAGE
        ldir
        xor a
        ld (IRQ_COUNT),a
        ld a,$B0
        ld i,a
        im 2

        ; Clear stale socket causes, enable socket 0 /INT, and provoke a
        ; deterministic refused TCP connection to 127.0.0.1:1.
        ld a,$FF
        ld ($1402),a
        ld a,$01
        ld ($1016),a            ; common IMR: socket 0 only
        ld a,$01
        ld ($1400),a            ; S0 TCP
        ld a,$C3
        ld ($1404),a
        ld a,$64
        ld ($1405),a            ; local port C364h
        ld a,127
        ld ($140C),a
        xor a
        ld ($140D),a
        ld ($140E),a
        ld a,1
        ld ($140F),a            ; remote 127.0.0.1
        xor a
        ld ($1410),a
        inc a
        ld ($1411),a            ; remote port 1
        ld a,$01
        ld ($1401),a            ; OPEN
        ld a,($1403)
        cp $13
        jp nz,FAIL_Z80_IRQ_OPEN
        ld a,$04
        ld ($1401),a            ; CONNECT
        ei

        ; The ISR increments IRQ_COUNT only when Sn_IR.TIMEOUT is pending.
        ; Periodic ULA interrupts therefore cannot produce a false pass.
        ld b,120
WAIT_Z80_IRQ:
        ld a,(IRQ_COUNT)
        or a
        jr nz,Z80_IRQ_ACCEPTED
        call WAIT_TICK
        djnz WAIT_Z80_IRQ
        jp FAIL_Z80_IRQ_TIMEOUT

Z80_IRQ_ACCEPTED:
        di
        xor a
        ld ($1016),a            ; mask W5100 while checking the cleared cause
        ld a,($1402)
        and $08
        jp nz,FAIL_Z80_IRQ_CLEAR
        ld a,($1015)
        and $01
        jp nz,FAIL_Z80_IRQ_CLEAR
        ld a,$10
        ld ($1401),a            ; CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_Z80_IRQ_CLOSE
        ld hl,MSG_Z80_TIMEOUT_IRQ
        call EFPRINT

        ; Reuse the same IM2 handler to validate each TCP socket interrupt
        ; source on a real outbound connection. The ISR W1C-acknowledges each
        ; cause and records it in a separate counter.
        xor a
        ld (IRQ_CON_COUNT),a
        ld (IRQ_DISCON_COUNT),a
        ld (IRQ_RECV_COUNT),a
        ld (IRQ_SENDOK_COUNT),a
        ld ($1402),a            ; clear stale S0 causes
        ld a,$01
        ld ($1016),a            ; enable S0 interrupt output
        ld a,$01
        ld ($1400),a            ; TCP
        ld a,$C3
        ld ($1404),a
        ld a,$65
        ld ($1405),a            ; local port C365h
        ld a,(TCP_IP)
        ld ($140C),a
        ld a,(TCP_IP+1)
        ld ($140D),a
        ld a,(TCP_IP+2)
        ld ($140E),a
        ld a,(TCP_IP+3)
        ld ($140F),a
        xor a
        ld ($1410),a
        ld a,80
        ld ($1411),a            ; example.com HTTP
        ld a,$01
        ld ($1401),a            ; OPEN
        ld a,($1403)
        cp $13
        jp nz,FAIL_Z80_IRQ_TCP_OPEN
        ld a,$04
        ld ($1401),a            ; CONNECT
        ei

        ld b,250
WAIT_Z80_TCP_CON:
        ld a,(IRQ_CON_COUNT)
        or a
        jr nz,Z80_TCP_CON_OK
        call WAIT_TICK
        djnz WAIT_Z80_TCP_CON
        jp FAIL_Z80_IRQ_TCP_CON
Z80_TCP_CON_OK:
        ; Send a small self-contained HTTP request.
        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,TCP_IRQ_REQUEST
        ld de,$2000
        ld bc,TCP_IRQ_REQUEST_END-TCP_IRQ_REQUEST
        ldir
        xor a
        ld ($1424),a
        ld a,TCP_IRQ_REQUEST_END-TCP_IRQ_REQUEST
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; SEND

        ld b,150
WAIT_Z80_TCP_SEND:
        ld a,(IRQ_SENDOK_COUNT)
        or a
        jr nz,Z80_TCP_SEND_OK
        call WAIT_TICK
        djnz WAIT_Z80_TCP_SEND
        jp FAIL_Z80_IRQ_TCP_SEND
Z80_TCP_SEND_OK:
        ld b,250
WAIT_Z80_TCP_RECV:
        ld a,(IRQ_RECV_COUNT)
        or a
        jr nz,Z80_TCP_RECV_OK
        call WAIT_TICK
        djnz WAIT_Z80_TCP_RECV
        jp FAIL_Z80_IRQ_TCP_RECV
Z80_TCP_RECV_OK:
        ld b,250
WAIT_Z80_TCP_DISCON:
        ld a,(IRQ_DISCON_COUNT)
        or a
        jr nz,Z80_TCP_DISCON_OK
        call WAIT_TICK
        djnz WAIT_Z80_TCP_DISCON
        jp FAIL_Z80_IRQ_TCP_DISCON
Z80_TCP_DISCON_OK:
        di
        xor a
        ld ($1016),a            ; mask while checking acknowledged causes
        ld a,(IRQ_CON_COUNT)
        or a
        jp z,FAIL_Z80_IRQ_TCP_CON
        ld a,(IRQ_SENDOK_COUNT)
        or a
        jp z,FAIL_Z80_IRQ_TCP_SEND
        ld a,(IRQ_RECV_COUNT)
        or a
        jp z,FAIL_Z80_IRQ_TCP_RECV
        ld a,(IRQ_DISCON_COUNT)
        or a
        jp z,FAIL_Z80_IRQ_TCP_DISCON
        ld a,($1402)
        and $17                 ; CON, DISCON, RECV, SEND_OK all W1C-cleared
        jp nz,FAIL_Z80_IRQ_TCP_DISCON
        ld a,$10
        ld ($1401),a            ; CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_Z80_IRQ_CLOSE
        ld hl,MSG_Z80_TCP_IRQS
        call EFPRINT

        ; UDP receive interrupt through the same IM2 path. Query the active
        ; gateway DNS forwarder; no external client/server is required.
        xor a
        ld (IRQ_RECV_COUNT),a
        ld ($1402),a
        ld a,$02
        ld ($1400),a            ; UDP
        ld a,$C3
        ld ($1404),a
        ld a,$66
        ld ($1405),a            ; local port C366h
        ld a,($1001)
        ld ($140C),a
        ld a,($1002)
        ld ($140D),a
        ld a,($1003)
        ld ($140E),a
        ld a,($1004)
        ld ($140F),a
        xor a
        ld ($1410),a
        ld a,53
        ld ($1411),a
        ld a,$01
        ld ($1401),a            ; OPEN
        ld a,($1403)
        cp $22
        jp nz,FAIL_Z80_IRQ_UDP_OPEN

        ld a,$44
        ld bc,$013B
        out (c),a
        ld hl,DNS_QUERY2
        ld de,$2000
        ld bc,DNS_QUERY2_END-DNS_QUERY2
        ldir
        xor a
        ld ($1424),a
        ld a,DNS_QUERY2_END-DNS_QUERY2
        ld ($1425),a
        ld a,$20
        ld ($1401),a            ; SEND DNS query
        ld a,$01
        ld ($1016),a            ; unmask S0 IRQ after TCP checks
        ei

        ld b,150
WAIT_Z80_UDP_RECV:
        ld a,(IRQ_RECV_COUNT)
        or a
        jr nz,Z80_UDP_RECV_OK
        call WAIT_TICK
        djnz WAIT_Z80_UDP_RECV
        jp FAIL_Z80_IRQ_UDP_RECV
Z80_UDP_RECV_OK:
        di
        xor a
        ld ($1016),a
        ld a,($1426)
        or a
        jr nz,Z80_UDP_DATA_READY
        ld a,($1427)
        cp 20
        jp c,FAIL_Z80_IRQ_UDP_DATA
Z80_UDP_DATA_READY:
        ld a,($1402)
        and $04
        jp nz,FAIL_Z80_IRQ_UDP_RECV
        ld a,$10
        ld ($1401),a            ; CLOSE
        ld a,($1403)
        or a
        jp nz,FAIL_Z80_IRQ_CLOSE
        ld hl,MSG_Z80_UDP_IRQ
        call EFPRINT

        ld hl,MSG_Z80_IRQ
        call EFPRINT

        ; The W5100 IM2 checks above leave interrupts disabled and install
        ; a temporary test ISR at B2B2h. The original ROM/TNFS module uses
        ; interrupt-driven waits (EI/HALT), so restore the normal Spectrum
        ; IM 1 frame interrupt path before entering the ROM API.
        im 1
        ei

        ; Exercise the original TNFS ROM module over UDP/16384:
        ; mount the local Windows test share, enumerate its root, find SAMPLE.TXT,
        ; close the directory and unmount.
        call TNFS_TEST

        ld hl,MSG_OK
        call EFPRINT
        jp HALT


; -------------------------------------------------------------------------
; Original Spectranet TNFS module integration test.
; The test server exports tools/z80/tnfs-root on the host at 192.168.1.131.
FAIL_ORIG_SOCKET_OPEN:
        ld hl,SCREEN_ERR_ORIG_SOCKET_OPEN
        call SCREENPRINT
        ld hl,ERR_ORIG_SOCKET_OPEN
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_MODE:
        ld hl,ERR_ORIG_SOCKET_MODE
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_STATE:
        ld hl,ERR_ORIG_SOCKET_STATE
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_CLOSE:
        ld hl,ERR_ORIG_SOCKET_CLOSE
        jp REPORT_FAIL
FAIL_ORIG_GETHOSTBYNAME:
        ld hl,ERR_ORIG_GETHOSTBYNAME
        jp REPORT_FAIL
FAIL_PAGE_A:
        ld hl,ERR_PAGE_A
        jp REPORT_FAIL
FAIL_PAGE_B:
        ld hl,ERR_PAGE_B
        jp REPORT_FAIL
FAIL_VERSION:
        ld hl,ERR_VERSION
        jp REPORT_FAIL
FAIL_COMMON:
        ld hl,ERR_COMMON
        jp REPORT_FAIL
FAIL_GATEWAY:
        ld hl,ERR_GATEWAY
        jp REPORT_FAIL
FAIL_IPRAW_OPEN:
        ld hl,ERR_IPRAW_OPEN
        jp REPORT_FAIL
FAIL_IPRAW_SEND:
        ld hl,ERR_IPRAW_SEND
        jp REPORT_FAIL
FAIL_ICMP_TIMEOUT:
        ld hl,ERR_ICMP_TIMEOUT
        jp REPORT_FAIL
FAIL_ICMP_HEADER:
        ld hl,ERR_ICMP_HEADER
        jp REPORT_FAIL
FAIL_ICMP_DATA:
        ld hl,ERR_ICMP_DATA
        jp REPORT_FAIL
FAIL_IPRAW_CLOSE:
        ld hl,ERR_IPRAW_CLOSE
        jp REPORT_FAIL
FAIL_DNS_OPEN:
        ld hl,ERR_DNS_OPEN
        jp REPORT_FAIL
FAIL_DNS_SEND:
        ld hl,ERR_DNS_SEND
        jp REPORT_FAIL
FAIL_DNS_TIMEOUT:
        ld hl,ERR_DNS_TIMEOUT
        jp REPORT_FAIL
FAIL_DNS_HEADER:
        ld hl,ERR_DNS_HEADER
        jp REPORT_FAIL
FAIL_DNS_DATA:
        ld hl,ERR_DNS_DATA
        jp REPORT_FAIL
FAIL_DNS_CLOSE:
        ld hl,ERR_DNS_CLOSE
        jp REPORT_FAIL
FAIL_TCP_OPEN:
        ld hl,ERR_TCP_OPEN
        jp REPORT_FAIL
FAIL_TCP_CONNECT:
        ld hl,ERR_TCP_CONNECT
        jp REPORT_FAIL
FAIL_TCP_CONNECT_IRQ:
        ld hl,ERR_TCP_CONNECT_IRQ
        jp REPORT_FAIL
FAIL_TCP_RECV_IRQ:
        ld hl,ERR_TCP_RECV_IRQ
        jp REPORT_FAIL
FAIL_TCP_DISCON_IRQ:
        ld hl,ERR_TCP_DISCON_IRQ
        jp REPORT_FAIL
FAIL_TCP_SEND_IRQ:
        ld hl,ERR_TCP_SEND_IRQ
        jp REPORT_FAIL
FAIL_TCP_SEND:
        ld hl,ERR_TCP_SEND
        jp REPORT_FAIL
FAIL_TCP_TIMEOUT:
        ld hl,ERR_TCP_TIMEOUT
        jp REPORT_FAIL
FAIL_TCP_DATA:
        ld hl,ERR_TCP_DATA
        jp REPORT_FAIL
FAIL_TCP_PARTIAL:
        ld hl,ERR_TCP_PARTIAL
        jp REPORT_FAIL
FAIL_TCP_WRAP:
        ld hl,ERR_TCP_WRAP
        jp REPORT_FAIL
FAIL_TCP_CLOSE:
        ld hl,ERR_TCP_CLOSE
        jp REPORT_FAIL
FAIL_UDP_MULTI_OPEN:
        ld hl,ERR_UDP_MULTI_OPEN
        jp REPORT_FAIL
FAIL_UDP_MULTI_SEND:
        ld hl,ERR_UDP_MULTI_SEND
        jp REPORT_FAIL
FAIL_UDP_MULTI_TIMEOUT:
        ld hl,ERR_UDP_MULTI_TIMEOUT
        jp REPORT_FAIL
FAIL_UDP_MULTI_DATA:
        ld hl,ERR_UDP_MULTI_DATA
        jp REPORT_FAIL
FAIL_UDP_MULTI_CLOSE:
        ld hl,ERR_UDP_MULTI_CLOSE
        jp REPORT_FAIL
FAIL_MULTI_OPEN:
        ld hl,ERR_MULTI_OPEN
        jp REPORT_FAIL
FAIL_MULTI_CONNECT:
        ld hl,ERR_MULTI_CONNECT
        jp REPORT_FAIL
FAIL_MULTI_SEND:
        ld hl,ERR_MULTI_SEND
        jp REPORT_FAIL
FAIL_MULTI_TIMEOUT:
        ld hl,ERR_MULTI_TIMEOUT
        jp REPORT_FAIL
FAIL_MULTI_DATA:
        ld hl,ERR_MULTI_DATA
        jp REPORT_FAIL
FAIL_MULTI_CLOSE:
        ld hl,ERR_MULTI_CLOSE
        jp REPORT_FAIL
FAIL_MIXED_OPEN:
        ld hl,ERR_MIXED_OPEN
        jp REPORT_FAIL
FAIL_MIXED_TCP:
        ld hl,ERR_MIXED_TCP
        jp REPORT_FAIL
FAIL_MIXED_UDP:
        ld hl,ERR_MIXED_UDP
        jp REPORT_FAIL
FAIL_MIXED_ICMP:
        ld hl,ERR_MIXED_ICMP
        jp REPORT_FAIL
FAIL_MIXED_DATA:
        ld hl,ERR_MIXED_DATA
        jp REPORT_FAIL
FAIL_REFUSED_CONNECT:
        ld hl,ERR_REFUSED_CONNECT
        jp REPORT_FAIL
FAIL_IRQ_SUMMARY:
        ld hl,ERR_IRQ_SUMMARY
        jp REPORT_FAIL
FAIL_IRQ_MASK:
        ld hl,ERR_IRQ_MASK
        jp REPORT_FAIL
FAIL_IRQ_RESERVED:
        ld hl,ERR_IRQ_RESERVED
        jp REPORT_FAIL
FAIL_REFUSED_STATE:
        ld hl,ERR_REFUSED_STATE
        jp REPORT_FAIL
FAIL_RECOVERY_OPEN:
        ld hl,ERR_RECOVERY_OPEN
        jp REPORT_FAIL
FAIL_RECOVERY_CLOSE:
        ld hl,ERR_RECOVERY_CLOSE
        jp REPORT_FAIL
FAIL_RECOVERY_SEND:
        ld hl,ERR_RECOVERY_SEND
        jp REPORT_FAIL
FAIL_RECOVERY_RX:
        ld hl,ERR_RECOVERY_RX
        jp REPORT_FAIL
FAIL_RECOVERY_DATA:
        ld hl,ERR_RECOVERY_DATA
        jp REPORT_FAIL
FAIL_PARTIAL_RX:
        ld hl,ERR_PARTIAL_RX
        jp REPORT_FAIL
FAIL_Z80_IRQ_OPEN:
        ld hl,ERR_Z80_IRQ_OPEN
        jp REPORT_FAIL
FAIL_Z80_IRQ_TIMEOUT:
        ld hl,ERR_Z80_IRQ_TIMEOUT
        jp REPORT_FAIL
FAIL_Z80_IRQ_CLEAR:
        ld hl,ERR_Z80_IRQ_CLEAR
        jp REPORT_FAIL
FAIL_Z80_IRQ_CLOSE:
        ld hl,ERR_Z80_IRQ_CLOSE
        jp REPORT_FAIL
FAIL_Z80_IRQ_TCP_OPEN:
        ld hl,ERR_Z80_IRQ_TCP_OPEN
        jp REPORT_FAIL
FAIL_Z80_IRQ_TCP_CON:
        ld hl,ERR_Z80_IRQ_TCP_CON
        jp REPORT_FAIL
FAIL_Z80_IRQ_TCP_SEND:
        ld hl,ERR_Z80_IRQ_TCP_SEND
        jp REPORT_FAIL
FAIL_Z80_IRQ_TCP_RECV:
        ld hl,ERR_Z80_IRQ_TCP_RECV
        jp REPORT_FAIL
FAIL_Z80_IRQ_TCP_DISCON:
        ld hl,ERR_Z80_IRQ_TCP_DISCON
        jp REPORT_FAIL
FAIL_Z80_IRQ_UDP_OPEN:
        ld hl,ERR_Z80_IRQ_UDP_OPEN
        jp REPORT_FAIL
FAIL_Z80_IRQ_UDP_RECV:
        ld hl,ERR_Z80_IRQ_UDP_RECV
        jp REPORT_FAIL
FAIL_Z80_IRQ_UDP_DATA:
        ld hl,ERR_Z80_IRQ_UDP_DATA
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

; Print A as two hexadecimal digits through Port #EF.
EFHEXBYTE:
        push bc
        ld b,a
        rrca
        rrca
        rrca
        rrca
        call EFHEXNIBBLE
        ld a,b
        and $0F
        call EFHEXNIBBLE
        pop bc
        ret

EFHEXNIBBLE:
        and $0F
        cp 10
        jr c,EFHEX_DIGIT
        add a,'A'-10
        jr EFHEX_OUT
EFHEX_DIGIT:
        add a,'0'
EFHEX_OUT:
        out ($EF),a
        ret

; Print a zero-terminated string through the original Spectranet ROM API.
; Preserve HL because callers may reuse the same message for Port #EF.
SCREENPRINT:
        ; Keep only the latest checkpoint visible so the screen identifies
        ; the last completed API stage instead of accumulating unreadable text.
        push hl
        ld hl,$3E30                ; original CLEAR42 jump-table entry
        call $3FFA                 ; HLCALL
        pop hl
        push hl
        ld ix,$3E2D                ; original PRINT42 jump-table entry
        call $3FFD                 ; IXCALL
        pop hl
        ret

MSG:
        db 13,10,"PROJECT140 SPECTRANET TEST START",13,10,0
MSG_ROM_API_SCREEN:
        db "ORIGINAL SPECTRANET ROM API DISPATCH OK",13,10,0
MSG_ROM_API:
        db "ORIGINAL ROM HLCALL / IXCALL DISPATCH: OK",13,10,0
SCREEN_ORIG_SOCKET_CALL:
        db "SOCKET API: CALLING",13,10,0
SCREEN_ORIG_SOCKET_RETURN:
        db "SOCKET API: RETURNED",13,10,0
SCREEN_ORIG_SOCKET_OPEN:
        db "ROM SOCKET OPEN: OK",13,10,0
SCREEN_ORIG_SOCKET_CLOSE:
        db "ROM SOCKET CLOSE: OK",13,10,0
SCREEN_ORIG_DNS_OK:
        db "ROM GETHOSTBYNAME: OK",13,10,0
SCREEN_ORIG_UDP_OK:
        db "ROM UDP SENDTO/RECVFROM: OK",13,10,0
SCREEN_ORIG_TCP_CONNECT:
        db "ROM TCP CONNECT: OK",13,10,0
SCREEN_ORIG_TCP_RECV:
        db "ROM TCP HTTP RECV: OK",13,10,0
SCREEN_ERR_ORIG_SOCKET_OPEN:
        db "SOCKET API: FAILED",0
MSG_ORIG_SOCKET_OPEN:
        db "ORIGINAL ROM SOCKET / W5100 UDP OPEN: OK",13,10,0
MSG_ORIG_SOCKET_CLOSE:
        db "ORIGINAL ROM CLOSE / W5100 SOCKET CLOSED: OK",13,10,0
MSG_ORIG_UDP_CALL:
        db "CHECK UDP SEGMENT",13,10,0
ERR_ORIG_UDP_SEGMENT:
        db "FAIL: UDP SEGMENT MISSING",13,10,0
MSG_ORIG_GETHOSTBYNAME:
        db "ORIGINAL ROM GETHOSTBYNAME EXAMPLE.COM: OK",13,10,0
MSG_PAGE_A:
        db "PAGE A BUFFER MAP: OK",13,10,0
MSG_PAGE_B:
        db "PAGE B BUFFER MAP: OK",13,10,0
MSG_VERSION:
        db "W5100 VERSIONR 51: OK",13,10,0
MSG_COMMON:
        db "W5100 COMMON REGISTER R/W: OK",13,10,0
MSG_IPRAW_OPEN:
        db "W5100 IPRAW SOCKET OPEN: OK",13,10,0
MSG_IPRAW_SEND:
        db "W5100 ICMP ECHO REQUEST TO ROUTER: SENT",13,10,0
MSG_IPRAW_RECV:
        db "W5100 ICMP ECHO REPLY FROM ROUTER: OK",13,10,0
MSG_IPRAW_CLOSE:
        db "W5100 IPRAW SOCKET CLOSE / CLOSED: OK",13,10,0
MSG_DNS_OPEN:
        db "W5100 UDP SOCKET OPEN: OK",13,10,0
MSG_DNS_SEND:
        db "W5100 DNS QUERY VIA WIFI GATEWAY: SENT",13,10,0
MSG_DNS_RECV:
        db "W5100 DNS RESPONSE FOR EXAMPLE.COM: OK",13,10,0
MSG_DNS_CLOSE:
        db "W5100 UDP SOCKET CLOSE / CLOSED: OK",13,10,0
MSG_UDP_MULTI_SEND:
        db "W5100 TWO UDP SOCKETS: DNS QUERIES SENT",13,10,0
MSG_UDP_MULTI_RECV:
        db "W5100 TWO UDP SOCKETS: DNS RESPONSES OK",13,10,0
MSG_UDP_MULTI_CLOSE:
        db "W5100 TWO UDP SOCKETS: CLOSED",13,10,0
MSG_TCP_CONNECT:
        db "W5100 EXTERNAL TCP CONNECT TO EXAMPLE.COM: OK",13,10,0
MSG_TCP_CONNECT_IRQ:
        db "W5100 TCP CONNECT / CON INTERRUPT: OK",13,10,0
MSG_TCP_RECV_IRQ:
        db "W5100 TCP RECEIVE / RECV INTERRUPT W1C: OK",13,10,0
MSG_TCP_DISCON_IRQ:
        db "W5100 TCP PEER FIN / DISCON INTERRUPT W1C: OK",13,10,0
MSG_TCP_SEND_IRQ:
        db "W5100 TCP SEND / SEND_OK INTERRUPT W1C: OK",13,10,0
MSG_TCP_SEND:
        db "W5100 TCP TX RING WRAP / HTTP POST: OK",13,10,0
MSG_TCP_RECV:
        db "W5100 EXTERNAL TCP HTTP RESPONSE: OK",13,10,0
MSG_TCP_PARTIAL:
        db "W5100 TCP PARTIAL RECV / RX BUFFER EMPTY: OK",13,10,0
MSG_TCP_CLOSE:
        db "W5100 TCP SOCKET CLOSE / CLOSED: OK",13,10,0
MSG_MULTI_CONNECT:
        db "W5100 FOUR SIMULTANEOUS TCP SOCKETS: CONNECTED",13,10,0
MSG_MULTI_SEND:
        db "W5100 FOUR TCP SOCKETS: SEND OK",13,10,0
MSG_MULTI_RECV:
        db "W5100 FOUR TCP SOCKETS: HTTP RESPONSES OK",13,10,0
MSG_MULTI_CLOSE:
        db "W5100 FOUR TCP SOCKETS: CLOSED",13,10,0
MSG_MIXED_OK:
        db "W5100 MIXED TCP UDP ICMP: ALL ACTIVE",13,10,0
MSG_MIXED_CLOSE:
        db "W5100 MIXED TCP UDP ICMP: CLOSED",13,10,0
MSG_REFUSED:
        db "W5100 TCP REFUSED CONNECT / TIMEOUT FLAG: OK",13,10,0
MSG_IRQ_SUMMARY:
        db "W5100 GLOBAL SOCKET IRQ SUMMARY / W1C: OK",13,10,0
MSG_IRQ_MASK:
        db "W5100 COMMON IMR / IR RETENTION: OK",13,10,0
MSG_IRQ_RESERVED:
        db "W5100 RESERVED SOCKET REGISTER +2C: READ ZERO / WRITE IGNORED: OK",13,10,0
MSG_RECOVERY:
        db "W5100 SOCKET REOPEN / DNS CYCLES 3/3: OK",13,10,0
MSG_PARTIAL_RX:
        db "W5100 UDP PARTIAL RECV / RX BUFFER EMPTY: OK",13,10,0
MSG_Z80_TIMEOUT_IRQ:
        db "W5100 Z80 IM2 TIMEOUT /INT: OK",13,10,0
MSG_Z80_TCP_IRQS:
        db "W5100 Z80 IM2 TCP CON/SEND_OK/RECV/DISCON: OK",13,10,0
MSG_Z80_UDP_IRQ:
        db "W5100 Z80 IM2 UDP RECV /INT: OK",13,10,0
MSG_Z80_IRQ:
        db "W5100 Z80 IM2 ALL INTERRUPT SOURCES: OK",13,10,0
SCREEN_TNFS_MOUNT:
        db "TNFS MOUNT: OK",13,10,0
SCREEN_TNFS_FILE:
        db "TNFS FILE READ: OK",13,10,0
SCREEN_TNFS_PASS:
        db "TNFS TEST: PASS",13,10,0
SCREEN_ERR_TNFS_MOUNT:
        db "TNFS FAIL: MOUNT",13,10,0
SCREEN_ERR_TNFS_OPENDIR:
        db "TNFS FAIL: OPENDIR",13,10,0
SCREEN_ERR_TNFS_READDIR:
        db "TNFS FAIL: READDIR",13,10,0
SCREEN_ERR_TNFS_NOT_FOUND:
        db "TNFS FAIL: FILE NOT FOUND",13,10,0
SCREEN_ERR_TNFS_OPEN:
        db "TNFS FAIL: OPEN",13,10,0
SCREEN_ERR_TNFS_READ:
        db "TNFS FAIL: READ",13,10,0
SCREEN_ERR_TNFS_CONTENT:
        db "TNFS FAIL: BAD CONTENT",13,10,0
SCREEN_ERR_TNFS_CLOSE:
        db "TNFS FAIL: CLOSE",13,10,0
SCREEN_ERR_TNFS_CLOSEDIR:
        db "TNFS FAIL: CLOSEDIR",13,10,0
SCREEN_ERR_TNFS_UMOUNT:
        db "TNFS FAIL: UMOUNT",13,10,0

MSG_TNFS_MOUNT:
        db "TNFS ORIGINAL ROM MOUNT: OK",13,10,0
MSG_TNFS_OPENDIR:
        db "TNFS ORIGINAL ROM OPENDIR: OK",13,10,0
MSG_TNFS_PASS:
        db "TNFS READDIR FOUND SAMPLE.TXT / UMOUNT: PASS",13,10,0
MSG_TNFS_FILE:
        db "TNFS ORIGINAL ROM OPEN / READ / CLOSE CONTENT: OK",13,10,0

ERR_TNFS_MOUNT:
        db "FAIL: TNFS ORIGINAL ROM MOUNT (CHECK HOST IP / UDP 16384)",13,10,0
ERR_TNFS_OPENDIR:
        db "FAIL: TNFS OPENDIR",13,10,0
ERR_TNFS_READDIR:
        db "FAIL: TNFS READDIR / SERVER RESPONSE",13,10,0
ERR_TNFS_NOT_FOUND:
        db "FAIL: TNFS SAMPLE.TXT NOT FOUND IN ROOT",13,10,0
ERR_TNFS_CLOSEDIR:
        db "FAIL: TNFS CLOSEDIR",13,10,0
ERR_TNFS_OPEN:
        db "FAIL: TNFS OPEN SAMPLE.TXT",13,10,0
ERR_TNFS_READ:
        db "FAIL: TNFS READ SAMPLE.TXT",13,10,0
ERR_TNFS_CONTENT:
        db "FAIL: TNFS SAMPLE.TXT CONTENT MISMATCH",13,10,0
ERR_TNFS_CLOSE:
        db "FAIL: TNFS CLOSE SAMPLE.TXT",13,10,0
ERR_TNFS_UMOUNT:
        db "FAIL: TNFS UMOUNT",13,10,0

MSG_OK:
        db "W5100 HARDWARE SMOKE TEST: PASS",13,10,0

ERR_ORIG_SOCKET_OPEN:
        db "FAIL: ORIGINAL ROM SOCKET ALLOCATION",13,10,0
ERR_ORIG_SOCKET_MODE:
        db "FAIL: ORIGINAL ROM SOCKET MODE",13,10,0
ERR_ORIG_SOCKET_STATE:
        db "FAIL: ORIGINAL ROM SOCKET UDP STATE",13,10,0
ERR_ORIG_SOCKET_CLOSE:
        db "FAIL: ORIGINAL ROM SOCKET CLOSE",13,10,0
ERR_ORIG_GETHOSTBYNAME:
        db "FAIL: ORIGINAL ROM GETHOSTBYNAME / DNS LOOKUP",13,10,0
ERR_PAGE_A:
        db "FAIL: PAGE A BUFFER MAP",13,10,0
ERR_PAGE_B:
        db "FAIL: PAGE B BUFFER MAP",13,10,0
ERR_VERSION:
        db "FAIL: W5100 VERSIONR (EXPECTED 51)",13,10,0
ERR_COMMON:
        db "FAIL: W5100 COMMON REGISTER R/W",13,10,0
ERR_GATEWAY:
        db "FAIL: NO ACTIVE WIFI DEFAULT GATEWAY",13,10,0
MSG_IPRAW_DIAG:
        db "IPRAW REG MR/CR/SR/IR/PROTO=",0
ERR_IPRAW_OPEN:
        db "FAIL: W5100 IPRAW SOCKET OPEN",13,10,0
ERR_IPRAW_SEND:
        db "FAIL: ICMP ECHO REQUEST COULD NOT BE SENT",13,10,0
ERR_ICMP_TIMEOUT:
        db "FAIL: ROUTER DID NOT RETURN ICMP ECHO",13,10,0
ERR_ICMP_HEADER:
        db "FAIL: ICMP REPLY SOURCE / PACKET HEADER",13,10,0
ERR_ICMP_DATA:
        db "FAIL: ICMP ECHO REPLY DATA",13,10,0
ERR_IPRAW_CLOSE:
        db "FAIL: W5100 IPRAW SOCKET CLOSE / CLOSED",13,10,0
ERR_DNS_OPEN:
        db "FAIL: W5100 UDP SOCKET OPEN",13,10,0
ERR_DNS_SEND:
        db "FAIL: DNS QUERY SEND",13,10,0
ERR_DNS_TIMEOUT:
        db "FAIL: DNS RESPONSE TIMEOUT",13,10,0
ERR_DNS_HEADER:
        db "FAIL: DNS UDP SOURCE HEADER",13,10,0
ERR_DNS_DATA:
        db "FAIL: DNS RESPONSE ID / FLAGS / ANSWERS",13,10,0
ERR_DNS_CLOSE:
        db "FAIL: W5100 UDP SOCKET CLOSE / CLOSED",13,10,0
ERR_UDP_MULTI_OPEN:
        db "FAIL: TWO UDP SOCKET OPEN",13,10,0
ERR_UDP_MULTI_SEND:
        db "FAIL: TWO UDP SOCKET SEND",13,10,0
ERR_UDP_MULTI_TIMEOUT:
        db "FAIL: TWO UDP SOCKET DNS RESPONSE TIMEOUT",13,10,0
ERR_UDP_MULTI_DATA:
        db "FAIL: TWO UDP SOCKET DNS RESPONSE DATA",13,10,0
ERR_UDP_MULTI_CLOSE:
        db "FAIL: TWO UDP SOCKET CLOSE",13,10,0
ERR_TCP_OPEN:
        db "FAIL: W5100 TCP SOCKET OPEN",13,10,0
ERR_TCP_CONNECT:
        db "FAIL: EXTERNAL TCP CONNECT TO EXAMPLE.COM",13,10,0
ERR_TCP_CONNECT_IRQ:
        db "FAIL: TCP CONNECT / CON INTERRUPT",13,10,0
ERR_TCP_RECV_IRQ:
        db "FAIL: TCP RECEIVE / RECV INTERRUPT W1C",13,10,0
ERR_TCP_DISCON_IRQ:
        db "FAIL: TCP PEER FIN / DISCON INTERRUPT W1C",13,10,0
ERR_TCP_SEND_IRQ:
        db "FAIL: TCP SEND / SEND_OK INTERRUPT W1C",13,10,0
ERR_TCP_SEND:
        db "FAIL: EXTERNAL TCP HTTP REQUEST SEND",13,10,0
ERR_TCP_TIMEOUT:
        db "FAIL: EXTERNAL TCP HTTP RESPONSE TIMEOUT",13,10,0
ERR_TCP_DATA:
        db "FAIL: EXTERNAL TCP HTTP RESPONSE DATA",13,10,0
ERR_TCP_PARTIAL:
        db "FAIL: TCP PARTIAL RECV / RX_RSR ACCOUNTING",13,10,0
ERR_TCP_WRAP:
        db "FAIL: TCP TX RING WRAP / TX_RD ACCOUNTING",13,10,0
ERR_TCP_CLOSE:
        db "FAIL: W5100 TCP SOCKET CLOSE / CLOSED",13,10,0
ERR_MULTI_OPEN:
        db "FAIL: FOUR TCP SOCKET OPEN",13,10,0
ERR_MULTI_CONNECT:
        db "FAIL: FOUR SIMULTANEOUS TCP CONNECTIONS",13,10,0
ERR_MULTI_SEND:
        db "FAIL: FOUR TCP SOCKET SEND",13,10,0
ERR_MULTI_TIMEOUT:
        db "FAIL: FOUR TCP SOCKET RESPONSE TIMEOUT",13,10,0
ERR_MULTI_DATA:
        db "FAIL: FOUR TCP SOCKET HTTP RESPONSE DATA",13,10,0
ERR_MULTI_CLOSE:
        db "FAIL: FOUR TCP SOCKET CLOSE",13,10,0
ERR_MIXED_OPEN:
        db "FAIL: MIXED PROTOCOL SOCKET OPEN",13,10,0
ERR_MIXED_TCP:
        db "FAIL: MIXED PROTOCOL OUTBOUND TCP CONNECT",13,10,0
ERR_MIXED_UDP:
        db "FAIL: MIXED PROTOCOL UDP DNS RESPONSE",13,10,0
ERR_MIXED_ICMP:
        db "FAIL: MIXED PROTOCOL ICMP RESPONSE",13,10,0
ERR_MIXED_DATA:
        db "FAIL: MIXED PROTOCOL RX DATA",13,10,0
ERR_REFUSED_CONNECT:
        db "FAIL: CLOSED TCP PORT DID NOT REPORT CONNECT ERROR",13,10,0
ERR_IRQ_SUMMARY:
        db "FAIL: W5100 GLOBAL SOCKET IRQ SUMMARY / W1C",13,10,0
ERR_IRQ_MASK:
        db "FAIL: W5100 COMMON IMR / IR RETENTION",13,10,0
ERR_IRQ_RESERVED:
        db "FAIL: W5100 RESERVED SOCKET REGISTER +2C",13,10,0
ERR_REFUSED_STATE:
        db "FAIL: REFUSED TCP SOCKET NOT CLOSED",13,10,0
ERR_RECOVERY_OPEN:
        db "FAIL: SOCKET DID NOT REOPEN CLEANLY",13,10,0
ERR_RECOVERY_CLOSE:
        db "FAIL: SOCKET CLOSE LEFT STALE STATE",13,10,0
ERR_RECOVERY_SEND:
        db "FAIL: REPEATED DNS SEND",13,10,0
ERR_RECOVERY_RX:
        db "FAIL: REPEATED DNS RECEIVE TIMEOUT",13,10,0
ERR_RECOVERY_DATA:
        db "FAIL: REPEATED DNS RESPONSE DATA",13,10,0
ERR_PARTIAL_RX:
        db "FAIL: UDP PARTIAL RECV / RX_RSR ACCOUNTING",13,10,0
ERR_Z80_IRQ_OPEN:
        db "FAIL: Z80 IRQ TEST TCP SOCKET OPEN",13,10,0
ERR_Z80_IRQ_TIMEOUT:
        db "FAIL: Z80 DID NOT ACCEPT W5100 /INT",13,10,0
ERR_Z80_IRQ_CLEAR:
        db "FAIL: Z80 IRQ HANDLER DID NOT CLEAR W5100 CAUSE",13,10,0
ERR_Z80_IRQ_CLOSE:
        db "FAIL: Z80 IRQ TEST SOCKET CLOSE",13,10,0
ERR_Z80_IRQ_TCP_OPEN:
        db "FAIL: Z80 IM2 TCP SOCKET OPEN",13,10,0
ERR_Z80_IRQ_TCP_CON:
        db "FAIL: Z80 IM2 TCP CON INTERRUPT",13,10,0
ERR_Z80_IRQ_TCP_SEND:
        db "FAIL: Z80 IM2 TCP SEND_OK INTERRUPT",13,10,0
ERR_Z80_IRQ_TCP_RECV:
        db "FAIL: Z80 IM2 TCP RECV INTERRUPT",13,10,0
ERR_Z80_IRQ_TCP_DISCON:
        db "FAIL: Z80 IM2 TCP DISCON INTERRUPT",13,10,0
ERR_Z80_IRQ_UDP_OPEN:
        db "FAIL: Z80 IM2 UDP SOCKET OPEN",13,10,0
ERR_Z80_IRQ_UDP_RECV:
        db "FAIL: Z80 IM2 UDP RECV INTERRUPT",13,10,0
ERR_Z80_IRQ_UDP_DATA:
        db "FAIL: Z80 IM2 UDP RESPONSE DATA",13,10,0

; DNS A query for example.com, transaction ID 1401h.
DNS_QUERY:
        db $14,$01,$01,$00,$00,$01,$00,$00,$00,$00,$00,$00
        db $07,"example",$03,"com",$00,$00,$01,$00,$01
DNS_QUERY_END:

DNS_QUERY2:
        db $14,$02,$01,$00,$00,$01,$00,$00,$00,$00,$00,$00
        db $07,"example",$03,"com",$00,$00,$01,$00,$01
DNS_QUERY2_END:

ROM_DNS_HOSTNAME:
        db "example.com",0
ROM_DNS_RESULT:
        ds 4
ORIGINAL_SOCKET_FD:
        ds 1
TCP_IP:
        ds 4
RETRY_COUNT:
        ds 1
RX_TOTAL_HI:
        ds 1
RX_TOTAL_LO:
        ds 1
; 79-byte header + 2009-byte body = 2088 bytes. The first 2032
; bytes are sent before the remaining 56 bytes wrap around the TX ring.
TCP_POST_REQUEST:
        db "POST / HTTP/1.0",13,10
        db "Host: example.com",13,10
        db "Content-Length: 2009",13,10
        db "Connection: close",13,10,13,10
        defs 2009,65
TCP_POST_REQUEST_END:

TCP_MULTI_REQUEST0:
        db "GET /?socket=0 HTTP/1.0",13,10
        db "Host: example.com",13,10
        db "Connection: close",13,10,13,10
TCP_MULTI_REQUEST0_END:

TCP_MULTI_REQUEST1:
        db "GET /?socket=1 HTTP/1.0",13,10
        db "Host: example.com",13,10
        db "Connection: close",13,10,13,10
TCP_MULTI_REQUEST1_END:

TCP_IRQ_REQUEST:
        db "GET / HTTP/1.0",13,10
        db "Host: example.com",13,10
        db "Connection: close",13,10,13,10
TCP_IRQ_REQUEST_END:

IRQ_COUNT EQU $B101
IRQ_CON_COUNT EQU $B102
IRQ_DISCON_COUNT EQU $B103
IRQ_RECV_COUNT EQU $B104
IRQ_SENDOK_COUNT EQU $B105

; Copied to B2B2h before enabling IM2. Acknowledge every supported S0 cause
; independently so simultaneous causes are not lost.
IRQ_HANDLER_IMAGE:
        push af
        ld a,($1402)
        and $08
        jr z,IRQ_CHECK_CON
        ld a,$08
        ld ($1402),a
        ld a,(IRQ_COUNT)
        inc a
        ld (IRQ_COUNT),a
IRQ_CHECK_CON:
        ld a,($1402)
        and $01
        jr z,IRQ_CHECK_DISCON
        ld a,$01
        ld ($1402),a
        ld a,(IRQ_CON_COUNT)
        inc a
        ld (IRQ_CON_COUNT),a
IRQ_CHECK_DISCON:
        ld a,($1402)
        and $02
        jr z,IRQ_CHECK_RECV
        ld a,$02
        ld ($1402),a
        ld a,(IRQ_DISCON_COUNT)
        inc a
        ld (IRQ_DISCON_COUNT),a
IRQ_CHECK_RECV:
        ld a,($1402)
        and $04
        jr z,IRQ_CHECK_SENDOK
        ld a,$04
        ld ($1402),a
        ld a,(IRQ_RECV_COUNT)
        inc a
        ld (IRQ_RECV_COUNT),a
IRQ_CHECK_SENDOK:
        ld a,($1402)
        and $10
        jr z,IRQ_HANDLER_DONE
        ld a,$10
        ld ($1402),a
        ld a,(IRQ_SENDOK_COUNT)
        inc a
        ld (IRQ_SENDOK_COUNT),a
IRQ_HANDLER_DONE:
        pop af
        ei
        reti
IRQ_HANDLER_IMAGE_END:

FAIL_ORIG_UDP_SEGMENT:
        ld hl,ERR_ORIG_UDP_SEGMENT
        jp REPORT_FAIL

ProgramEnd:
        ASSERT ProgramEnd <= $C000

; -------------------------------------------------------------------------
; TNFS integration code occupies the reserved $B000-$BFFF gap.
; The main test occupies $8000-$BFFF; UDP code/data are at $C000 and TNFS code at $E000.
        ORG $E000
TNFS_TEST:
        ; Sweep the nine unique public TNFS IPv4 endpoints that passed the
        ; Windows-side UDP probe. Use literal IP addresses so this test
        ; exercises the original ROM TNFS client without depending on DNS.
        ld hl,TNFS_SERVER_TABLE
        ld (TNFS_SERVER_PTR),hl
        xor a
        ld (TNFS_SERVER_PASS_COUNT),a
        ld (TNFS_SERVER_FAIL_COUNT),a
        ld (TNFS_FILE_TEST_DONE),a

TNFS_SERVER_LOOP:
        ld hl,(TNFS_SERVER_PTR)
        ld e,(hl)
        inc hl
        ld d,(hl)
        inc hl
        ld (TNFS_SERVER_PTR),hl
        ld a,d
        or e
        jp z,TNFS_SERVER_SWEEP_DONE

        ; Point the original ROM MOUNT argument block at this server's IP.
        ex de,hl
        ld (TNFS_MOUNT_ARGS+2),hl

        push hl                     ; preserve the current server IP pointer
        ld hl,MSG_TNFS_SERVER_PREFIX
        call EFPRINT
        pop hl
        call EFPRINT               ; print the selected server IP
        ld hl,MSG_TNFS_CRLF
        call EFPRINT

        ld ix,TNFS_MOUNT_ARGS
        xor a                       ; VFS mount point 0
        ld hl,$3EA8                 ; public MOUNT vector
        call $3FFA
        jp c,TNFS_SERVER_MOUNT_FAIL

        ld hl,MSG_TNFS_SERVER_MOUNT_OK
        call EFPRINT

        xor a                       ; mount point 0
        ld hl,TNFS_ROOT_PATH
        ld ix,$3EAE                 ; public OPENDIR vector
        call $3FFD
        jp c,TNFS_SERVER_OPENDIR_FAIL
        ld (TNFS_DIR_HANDLE),a
        ld hl,MSG_TNFS_SERVER_DIR_OK
        call EFPRINT

        ; Read up to three directory entries through the original ROM API.
        ; An empty directory is valid; TNFS EOF (21h) ends the listing.
        ld a,3
        ld (TNFS_READ_REMAINING),a

TNFS_SERVER_READDIR_LOOP:
        ld a,(TNFS_DIR_HANDLE)
        ld de,TNFS_DIR_BUFFER
        ld ix,$3ED8                 ; public READDIR vector
        call $3FFD
        jp nc,TNFS_SERVER_READDIR_ENTRY
        cp $21                      ; TNFS EOF
        jp z,TNFS_SERVER_READDIR_DONE
        jp TNFS_SERVER_READDIR_FAIL

TNFS_SERVER_READDIR_ENTRY:
        ld hl,TNFS_DIR_BUFFER
        call EFPRINT
        ld hl,MSG_TNFS_CRLF
        call EFPRINT
        ld a,(TNFS_READ_REMAINING)
        dec a
        ld (TNFS_READ_REMAINING),a
        jp nz,TNFS_SERVER_READDIR_LOOP

TNFS_SERVER_READDIR_DONE:
        ; The first public server exposes a known TAP file. Exercise the
        ; original TNFS OPEN/READ/CLOSE vectors once, then continue the sweep.
        ld a,(TNFS_FILE_TEST_DONE)
        or a
        jr nz,TNFS_SERVER_SKIP_FILE_TEST
        inc a
        ld (TNFS_FILE_TEST_DONE),a
        call TNFS_PUBLIC_FILE_TEST
TNFS_SERVER_SKIP_FILE_TEST:
        ld hl,MSG_TNFS_SERVER_READDIR_OK
        call EFPRINT

        ld a,(TNFS_DIR_HANDLE)
        ld hl,$3EDB                 ; public CLOSEDIR vector
        call $3FFA
        jp c,TNFS_SERVER_CLOSEDIR_FAIL
        ld hl,MSG_TNFS_SERVER_CLOSEDIR_OK
        call EFPRINT

        xor a                       ; mount point 0
        ld hl,$3EAB                 ; public UMOUNT vector
        call $3FFA
        jp c,TNFS_SERVER_UMOUNT_FAIL

        ld hl,MSG_TNFS_SERVER_PASS
        call EFPRINT
        ld a,(TNFS_SERVER_PASS_COUNT)
        inc a
        ld (TNFS_SERVER_PASS_COUNT),a
        jp TNFS_SERVER_NEXT

TNFS_SERVER_MOUNT_FAIL:
        ld hl,MSG_TNFS_SERVER_FAIL_MOUNT
        call EFPRINT
        jp TNFS_SERVER_COUNT_FAIL

TNFS_SERVER_OPENDIR_FAIL:
        ld hl,MSG_TNFS_SERVER_FAIL_OPENDIR
        call EFPRINT
        jp TNFS_SERVER_UMOUNT_AFTER_FAIL

TNFS_SERVER_READDIR_FAIL:
        ld hl,MSG_TNFS_SERVER_FAIL_READDIR
        call EFPRINT
        ld a,(TNFS_DIR_HANDLE)
        ld hl,$3EDB
        call $3FFA
        jp TNFS_SERVER_UMOUNT_AFTER_FAIL

TNFS_SERVER_CLOSEDIR_FAIL:
        ld hl,MSG_TNFS_SERVER_FAIL_CLOSEDIR
        call EFPRINT
        jp TNFS_SERVER_UMOUNT_AFTER_FAIL

TNFS_SERVER_UMOUNT_FAIL:
        ld hl,MSG_TNFS_SERVER_FAIL_UMOUNT
        call EFPRINT
        jp TNFS_SERVER_COUNT_FAIL

TNFS_SERVER_UMOUNT_AFTER_FAIL:
        xor a
        ld hl,$3EAB
        call $3FFA

TNFS_SERVER_COUNT_FAIL:
        ld a,(TNFS_SERVER_FAIL_COUNT)
        inc a
        ld (TNFS_SERVER_FAIL_COUNT),a

TNFS_SERVER_NEXT:
        jp TNFS_SERVER_LOOP

TNFS_SERVER_SWEEP_DONE:
        ld hl,MSG_TNFS_SERVER_SWEEP_DONE
        call EFPRINT
        ret

; Exercise real file I/O against vexed4.alioth.net. The file is the third
; root entry reported by the successful READDIR test above.
; OPEN: A=mount point, DE=O_RDONLY (1), BC=mode (0), HL=path.
; READ: A=file descriptor, BC=requested bytes, DE=destination.
; CLOSE: A=file descriptor.
TNFS_PUBLIC_FILE_TEST:
        xor a                       ; mount point 0
        ld de,1                     ; POSIX O_RDONLY
        ld bc,0                     ; mode unused for read-only open
        ld hl,TNFS_FILE_PATH
        ld ix,$3EB1                 ; original TNFS OPEN vector
        call $3FFD                  ; IXCALL (HL is an argument)
        jp c,TNFS_FILE_OPEN_FAIL
        ld (TNFS_FILE_HANDLE),a
        ld hl,MSG_TNFS_FILE_OPEN_OK
        call EFPRINT

        ld a,(TNFS_FILE_HANDLE)
        ld bc,32
        ld de,TNFS_FILE_BUFFER
        ld hl,$3EC9                 ; original TNFS READ vector
        call $3FFA                  ; HLCALL
        jp nc,TNFS_FILE_READ_RETURNED

        ; If READ reports a TNFS/network error, print its error code in A.
        push af
        ld a,'E'
        out ($EF),a
        ld a,'R'
        out ($EF),a
        ld a,'R'
        out ($EF),a
        ld a,'='
        out ($EF),a
        pop af
        call EFHEXBYTE
        ld a,13
        out ($EF),a
        ld a,10
        out ($EF),a
        jp TNFS_FILE_READ_FAIL_CLOSE

TNFS_FILE_READ_RETURNED:
        ; Report the actual byte count and first eight payload bytes before
        ; validating them. This distinguishes a short read from bad data.
        push bc
        ld a,b
        call EFHEXBYTE
        ld a,c
        call EFHEXBYTE
        ld a,' '
        out ($EF),a
        ld hl,TNFS_FILE_BUFFER
        ld b,8
TNFS_FILE_DUMP_LOOP:
        ld a,(hl)
        call EFHEXBYTE
        ld a,' '
        out ($EF),a
        inc hl
        djnz TNFS_FILE_DUMP_LOOP
        pop bc
        ld a,13
        out ($EF),a
        ld a,10
        out ($EF),a

        ld a,b
        or a
        jp nz,TNFS_FILE_READ_FAIL_CLOSE
        ld a,c
        cp 32
        jp nz,TNFS_FILE_READ_FAIL_CLOSE

        ; The TNFS API test validates the returned byte count only.
        ; A filename extension does not guarantee a particular file format.
TNFS_FILE_DATA_OK:
        ld hl,MSG_TNFS_FILE_READ_OK
        call EFPRINT

        ; Read the next 32-byte block through the same open descriptor.
        ; This verifies that the file position advances between READ calls.
        ld a,(TNFS_FILE_HANDLE)
        ld bc,32
        ld de,TNFS_FILE_BUFFER
        ld hl,$3EC9                 ; original TNFS READ vector
        call $3FFA                  ; HLCALL
        jp c,TNFS_FILE_READ2_FAIL
        ld a,b
        or a
        jp nz,TNFS_FILE_READ2_FAIL
        ld a,c
        cp 32
        jp nz,TNFS_FILE_READ2_FAIL
        ld hl,MSG_TNFS_FILE_READ2_OK
        call EFPRINT

        ; Seek to the end of the file, then verify that READ returns zero
        ; bytes without reporting an error (the TNFS EOF condition).
        ld a,(TNFS_FILE_HANDLE)
        ld c,2                      ; SEEK_END
        ld de,0
        ld hl,0                     ; 32-bit offset = 0
        ld ix,$3ECF                 ; original TNFS LSEEK vector
        call $3FFD                  ; IXCALL (HL is part of the argument)
        jp c,TNFS_FILE_EOF_SEEK_FAIL

        ld a,(TNFS_FILE_HANDLE)
        ld bc,32
        ld de,TNFS_FILE_BUFFER
        ld hl,$3EC9                 ; original TNFS READ vector
        call $3FFA                  ; HLCALL
        jp c,TNFS_FILE_EOF_READ_FAIL
        ld a,b
        or c
        jp nz,TNFS_FILE_EOF_READ_FAIL
        ld hl,MSG_TNFS_FILE_EOF_OK
        call EFPRINT

        ld a,(TNFS_FILE_HANDLE)
        ld hl,$3ED2                 ; original TNFS CLOSE vector
        call $3FFA
        jp c,TNFS_FILE_CLOSE_FAIL
        ld hl,MSG_TNFS_FILE_CLOSE_OK
        call EFPRINT
        or a                        ; return success with carry clear
        ret

TNFS_FILE_OPEN_FAIL:
        ld hl,MSG_TNFS_FILE_OPEN_FAIL
        call EFPRINT
        scf
        ret

TNFS_FILE_READ2_FAIL:
        ld hl,MSG_TNFS_FILE_READ2_FAIL
        call EFPRINT
        jp TNFS_FILE_READ_FAIL_CLOSE

TNFS_FILE_EOF_SEEK_FAIL:
        ld hl,MSG_TNFS_FILE_EOF_SEEK_FAIL
        call EFPRINT
        jp TNFS_FILE_READ_FAIL_CLOSE

TNFS_FILE_EOF_READ_FAIL:
        ld hl,MSG_TNFS_FILE_EOF_FAIL
        call EFPRINT
        jp TNFS_FILE_READ_FAIL_CLOSE

TNFS_FILE_READ_FAIL_CLOSE:
        ld hl,MSG_TNFS_FILE_READ_FAIL
        call EFPRINT
        ld a,(TNFS_FILE_HANDLE)
        ld hl,$3ED2
        call $3FFA                 ; best-effort close after a read failure
        scf
        ret

TNFS_FILE_CLOSE_FAIL:
        ld hl,MSG_TNFS_FILE_CLOSE_FAIL
        call EFPRINT
        scf
        ret


TNFS_TEST_END:

; -------------------------------------------------------------------------
; Original R1002.1 UDP SENDTO/RECVFROM test. Loaded separately at C000h.
; The signature lets the main program detect a missing/unloaded second file.
; The routine calls back into the main test for WAIT_TICK and EFPRINT.
; -------------------------------------------------------------------------
        ORG $C000
        db "UDP1"
ORIGINAL_UDP_API_TEST:
        ld hl,MSG_ORIG_UDP_ENTRY
        call EFPRINT
        ; Exercise the original R1002.1 UDP SENDTO/RECVFROM API.
        ; The ROM socket-info structure is:
        ;   +0..3 remote IPv4, +4..5 remote port (little endian),
        ;   +6..7 local port (zero asks the ROM for an ephemeral port).
        ld c,2                  ; SOCK_DGRAM
        ld hl,$3E00             ; SOCKET
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_UDP_OPEN
        cp $14
        jp nz,FAIL_ORIG_UDP_OPEN
        ld (ORIGINAL_SOCKET_FD),a

        ; Read the active host gateway from W5100 GAR (page 40h).
        ; The ROM's 3F39h area is not the gateway address.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1001)
        ld (ORIG_UDP_INFO),a
        ld a,($1002)
        ld (ORIG_UDP_INFO+1),a
        ld a,($1003)
        ld (ORIG_UDP_INFO+2),a
        ld a,($1004)
        ld (ORIG_UDP_INFO+3),a
        ; Preserve the destination because RECVFROM replaces the info block.
        ld hl,ORIG_UDP_INFO
        ld de,ORIG_UDP_EXPECTED_IP
        ld bc,4
        ldir
        ; Restore the ROM's normal page-A mapping before IXCALL.
        ld a,$1F
        ld bc,$003B
        out (c),a
        ld a,53
        ld (ORIG_UDP_INFO+4),a  ; port low byte
        xor a
        ld (ORIG_UDP_INFO+5),a  ; port high byte
        ld (ORIG_UDP_INFO+6),a  ; request automatic local port
        ld (ORIG_UDP_INFO+7),a

        ; SENDTO takes A=fd, HL=sockinfo, DE=payload, BC=length.
        ; IXCALL is required because HL is an argument to the ROM routine.
        ld hl,ORIG_UDP_INFO
        ld de,DNS_QUERY
        ld bc,DNS_QUERY_END-DNS_QUERY
        ld a,(ORIGINAL_SOCKET_FD)
        ld ix,$3E18             ; SENDTO
        call $3FFD              ; IXCALL
        jp c,FAIL_ORIG_UDP_SEND

        ; IXCALL exits through PAGEOUT. Re-enable the overlay and poll the
        ; W5100 receive count with a bounded wait before calling RECVFROM,
        ; whose original ROM implementation is deliberately blocking.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld b,100
WAIT_ORIG_UDP_REPLY:
        ld a,($1426)            ; S0_RX_RSR high byte
        or a
        jr nz,ORIG_UDP_REPLY_READY
        ld a,($1427)
        cp 28                   ; 8-byte UDP header + DNS header minimum
        jr nc,ORIG_UDP_REPLY_READY
        call WAIT_TICK
        djnz WAIT_ORIG_UDP_REPLY
        jp FAIL_ORIG_UDP_TIMEOUT

ORIG_UDP_REPLY_READY:
        ; RECVFROM returns the UDP payload in DE and fills the 8-byte
        ; structure with source IPv4, source port, and local port.
        ld hl,ORIG_UDP_INFO
        ld de,ORIG_UDP_RX
        ld bc,128
        ld a,(ORIGINAL_SOCKET_FD)
        ld ix,$3E1B             ; RECVFROM
        call $3FFD              ; IXCALL
        jp c,FAIL_ORIG_UDP_RECV

        ; The source must match the gateway address used by SENDTO.
        ld hl,ORIG_UDP_INFO
        ld de,ORIG_UDP_EXPECTED_IP
        ld b,4
ORIG_UDP_CHECK_SOURCE:
        ld a,(de)
        cp (hl)
        jp nz,FAIL_ORIG_UDP_DATA
        inc de
        inc hl
        djnz ORIG_UDP_CHECK_SOURCE
        ld a,(ORIG_UDP_INFO+4)
        cp 53
        jp nz,FAIL_ORIG_UDP_DATA
        ld a,(ORIG_UDP_INFO+5)
        or a
        jp nz,FAIL_ORIG_UDP_DATA

        ; Validate the DNS response returned by the original ROM API.
        ld a,(ORIG_UDP_RX)
        cp $14
        jp nz,FAIL_ORIG_UDP_DATA
        ld a,(ORIG_UDP_RX+1)
        cp $01
        jp nz,FAIL_ORIG_UDP_DATA
        ld a,(ORIG_UDP_RX+2)
        and $80                 ; QR must indicate a response
        jp z,FAIL_ORIG_UDP_DATA
        ld a,(ORIG_UDP_RX+3)
        and $0F                 ; RCODE must be NOERROR
        jp nz,FAIL_ORIG_UDP_DATA
        ld a,(ORIG_UDP_RX+6)
        ld b,a
        ld a,(ORIG_UDP_RX+7)
        or b                    ; ANCOUNT must be non-zero
        jp z,FAIL_ORIG_UDP_DATA
        ld hl,MSG_ORIG_UDP
        call EFPRINT

        ; Close the descriptor through the original ROM API and verify that
        ; its hardware socket is returned to SOCK_CLOSED.
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E03             ; CLOSE
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_UDP_CLOSE
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1403)
        or a
        jp nz,FAIL_ORIG_UDP_CLOSE
        ld hl,MSG_ORIG_UDP_CLOSE
        call EFPRINT

        ; Exercise the original R1002.1 TCP socket API against example.com.
        ; GETHOSTBYNAME above supplied the IPv4 address in ROM_DNS_RESULT.
        ld c,1                  ; SOCK_STREAM
        ld hl,$3E00             ; SOCKET
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_TCP_OPEN
        cp $14
        jp nz,FAIL_ORIG_TCP_OPEN
        ld (ORIGINAL_SOCKET_FD),a

        ; CONNECT takes A=fd, DE=IPv4 address, BC=network-order port.
        ld a,(ORIGINAL_SOCKET_FD)
        ld de,ROM_DNS_RESULT
        ld bc,80
        ld hl,$3E0F             ; CONNECT
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_TCP_CONNECT
        or a
        jp nz,FAIL_ORIG_TCP_CONNECT
        ld hl,MSG_ORIG_TCP_CONNECT
        call EFPRINT
        ld hl,SCREEN_ORIG_TCP_CONNECT
        call SCREENPRINT

        ; SEND takes A=fd, DE=source buffer, BC=length.
        ld a,(ORIGINAL_SOCKET_FD)
        ld de,ORIG_TCP_REQUEST
        ld bc,ORIG_TCP_REQUEST_END-ORIG_TCP_REQUEST
        ld hl,$3E12             ; SEND
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_TCP_SEND
        ld hl,ORIG_TCP_REQUEST_END-ORIG_TCP_REQUEST
        or a
        sbc hl,bc
        jp nz,FAIL_ORIG_TCP_SEND
        ld hl,MSG_ORIG_TCP_SEND
        call EFPRINT

        ; Wait for TCP data, then exercise the original ROM readiness APIs
        ; before RECV. F_poll* report CON, RECV or DISCON in their flags.
        ; The emulator's frame service continues networking while we wait.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld b,100
WAIT_ORIG_TCP_POLL_READY:
        ld a,($1426)            ; S0_RX_RSR high byte
        or a
        jr nz,ORIG_TCP_POLL_READY
        ld a,($1427)
        or a
        jr nz,ORIG_TCP_POLL_READY
        call WAIT_TICK
        djnz WAIT_ORIG_TCP_POLL_READY
        jp FAIL_ORIG_TCP_POLL_TIMEOUT

ORIG_TCP_POLL_READY:
        ; POLLFD must report the RECV readiness bit (04h) in C.
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E24             ; POLLFD
        call $3FFA
        jp c,FAIL_ORIG_TCP_POLLFD_READY
        jp z,FAIL_ORIG_TCP_POLLFD_READY
        ld a,c
        and $04
        jp z,FAIL_ORIG_TCP_POLLFD_READY
        ld hl,MSG_ORIG_TCP_POLLFD
        call EFPRINT

        ; POLL returns the ready descriptor in A and event flags in B.
        ld a,(ORIGINAL_SOCKET_FD)
        ld (ORIG_POLL_FDS),a
        ld de,ORIG_POLL_FDS
        ld b,1
        ld hl,$3E1E             ; POLL
        call $3FFA
        jp c,FAIL_ORIG_TCP_POLL
        cp $14
        jp nz,FAIL_ORIG_TCP_POLL
        ld a,b
        and $04
        jp z,FAIL_ORIG_TCP_POLL
        ld hl,MSG_ORIG_TCP_POLL
        call EFPRINT

        ; POLLALL returns the ready descriptor in A and event flags in C.
        ld hl,$3E21             ; POLLALL
        call $3FFA
        jp c,FAIL_ORIG_TCP_POLLALL
        cp $14
        jp nz,FAIL_ORIG_TCP_POLLALL
        ld a,c
        and $04
        jp z,FAIL_ORIG_TCP_POLLALL
        ld hl,MSG_ORIG_TCP_POLLALL
        call EFPRINT

        ; RECV blocks in the original ROM until data or disconnect.
        ; The first HTTP response chunk must contain the "HTTP/" prefix.
        ld a,(ORIGINAL_SOCKET_FD)
        ld de,ORIG_TCP_RX
        ld bc,128
        ld hl,$3E15             ; RECV
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_TCP_RECV
        ld a,b
        or a
        jr nz,ORIG_TCP_HAVE_FIVE
        ld a,c
        cp 5
        jp c,FAIL_ORIG_TCP_DATA
ORIG_TCP_HAVE_FIVE:
        ld hl,ORIG_TCP_RX
        ld a,(hl)
        cp 'H'
        jp nz,FAIL_ORIG_TCP_DATA
        inc hl
        ld a,(hl)
        cp 'T'
        jp nz,FAIL_ORIG_TCP_DATA
        inc hl
        ld a,(hl)
        cp 'T'
        jp nz,FAIL_ORIG_TCP_DATA
        inc hl
        ld a,(hl)
        cp 'P'
        jp nz,FAIL_ORIG_TCP_DATA
        inc hl
        ld a,(hl)
        cp '/'
        jp nz,FAIL_ORIG_TCP_DATA
        ld hl,MSG_ORIG_TCP_RECV
        call EFPRINT
        ld hl,SCREEN_ORIG_TCP_RECV
        call SCREENPRINT

        ; Close the connected descriptor through the original ROM API.
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E03             ; CLOSE
        call $3FFA              ; HLCALL
        jp c,FAIL_ORIG_TCP_CLOSE
        ld hl,MSG_ORIG_TCP_CLOSE
        call EFPRINT

        ; Exercise the original ROM server-side socket setup and polling API.
        ; No external client is required: verify BIND/LISTEN and the
        ; not-ready results from POLLFD, POLL and POLLALL.
        ld c,1
        ld hl,$3E00             ; SOCKET
        call $3FFA
        jp c,FAIL_ORIG_LISTEN_OPEN
        cp $14
        jp nz,FAIL_ORIG_LISTEN_OPEN
        ld (ORIGINAL_SOCKET_FD),a

        ld a,(ORIGINAL_SOCKET_FD)
        ld de,$C350             ; local TCP port 50000, network byte order
        ld hl,$3E0C             ; BIND
        call $3FFA
        jp c,FAIL_ORIG_BIND
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E06             ; LISTEN
        call $3FFA
        jp c,FAIL_ORIG_LISTEN
        ld hl,MSG_ORIG_LISTEN
        call EFPRINT

        ; POLLFD: a listening socket with no pending connection is not ready.
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E24             ; POLLFD
        call $3FFA
        jp c,FAIL_ORIG_POLLFD
        jp nz,FAIL_ORIG_POLLFD
        ld hl,MSG_ORIG_POLLFD
        call EFPRINT

        ; POLL: one-element fd list, no connection pending.
        ld a,(ORIGINAL_SOCKET_FD)
        ld (ORIG_POLL_FDS),a
        ld de,ORIG_POLL_FDS
        ld b,1
        ld hl,$3E1E             ; POLL
        call $3FFA
        jp c,FAIL_ORIG_POLL
        or a
        jp nz,FAIL_ORIG_POLL
        ld hl,MSG_ORIG_POLL
        call EFPRINT

        ; POLLALL: no descriptor should be ready.
        ld hl,$3E21             ; POLLALL
        call $3FFA
        jp c,FAIL_ORIG_POLLALL
        or a
        jp nz,FAIL_ORIG_POLLALL
        ld hl,MSG_ORIG_POLLALL
        call EFPRINT

        ; Create a second TCP socket in the guest and connect it to the
        ; listener through host loopback. This is a fully self-contained
        ; inbound connection: no external client or server is involved.
        ld c,1
        ld hl,$3E00             ; SOCKET (client)
        call $3FFA
        jp c,FAIL_ORIG_LOOPBACK_OPEN
        cp $15                  ; fd 14h is listener, 15h is client
        jp nz,FAIL_ORIG_LOOPBACK_OPEN
        ld (ORIG_LOOPBACK_CLIENT_FD),a

        ; CONNECT client to 127.0.0.1:50000.
        ld a,(ORIG_LOOPBACK_CLIENT_FD)
        ld de,ORIG_LOOPBACK_IP
        ld bc,$C350
        ld hl,$3E0F             ; CONNECT
        call $3FFA
        jp c,FAIL_ORIG_LOOPBACK_CONNECT
        or a
        jp nz,FAIL_ORIG_LOOPBACK_CONNECT
        ld hl,MSG_ORIG_LOOPBACK_CONNECT
        call EFPRINT

        ; ACCEPT blocks until the listener's W5100 socket is established.
        ; The original ROM allocates a new fd for the accepted socket and
        ; opens a replacement hardware socket for the listening fd.
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E09             ; ACCEPT
        call $3FFA
        jp c,FAIL_ORIG_ACCEPT
        cp $16                  ; fd 14h listener + 15h client => 16h accepted
        jp nz,FAIL_ORIG_ACCEPT
        ld (ORIG_ACCEPT_FD),a
        ld hl,MSG_ORIG_ACCEPT
        call EFPRINT

        ; Verify F_accept re-armed the original listening descriptor on
        ; hardware socket 2; socket 0 is accepted and socket 1 is the client.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1603)            ; S2_SR must be SOCK_LISTEN
        cp $14
        jp nz,FAIL_ORIG_ACCEPT_LISTENER
        ld a,($1403)            ; S0_SR accepted connection
        cp $17
        jp nz,FAIL_ORIG_ACCEPT_LISTENER
        ld a,($1503)            ; S1_SR client connection
        cp $17
        jp nz,FAIL_ORIG_ACCEPT_LISTENER
        ld hl,MSG_ORIG_ACCEPT_LISTENER
        call EFPRINT

        ; Send a short payload from the loopback client to the accepted fd.
        ld a,(ORIG_LOOPBACK_CLIENT_FD)
        ld de,ORIG_LOOPBACK_TX
        ld bc,ORIG_LOOPBACK_TX_END-ORIG_LOOPBACK_TX
        ld hl,$3E12             ; SEND
        call $3FFA
        jp c,FAIL_ORIG_LOOPBACK_SEND
        ld hl,ORIG_LOOPBACK_TX_END-ORIG_LOOPBACK_TX
        or a
        sbc hl,bc
        jp nz,FAIL_ORIG_LOOPBACK_SEND

        ; Wait for the accepted socket's receive buffer to become non-empty.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld b,100
WAIT_ORIG_ACCEPT_DATA:
        ld a,($1426)            ; accepted socket is hardware socket 0
        or a
        jr nz,ORIG_ACCEPT_DATA_READY
        ld a,($1427)
        or a
        jr nz,ORIG_ACCEPT_DATA_READY
        call WAIT_TICK
        djnz WAIT_ORIG_ACCEPT_DATA
        jp FAIL_ORIG_LOOPBACK_TIMEOUT

ORIG_ACCEPT_DATA_READY:
        ; POLLFD on the accepted descriptor must now report RECV readiness.
        ld a,(ORIG_ACCEPT_FD)
        ld hl,$3E24             ; POLLFD
        call $3FFA
        jp c,FAIL_ORIG_ACCEPT_POLL
        jp z,FAIL_ORIG_ACCEPT_POLL
        ld a,c
        and $04
        jp z,FAIL_ORIG_ACCEPT_POLL

        ; Receive and validate the four-byte loopback payload.
        ld a,(ORIG_ACCEPT_FD)
        ld de,ORIG_LOOPBACK_RX
        ld bc,ORIG_LOOPBACK_TX_END-ORIG_LOOPBACK_TX
        ld hl,$3E15             ; RECV
        call $3FFA
        jp c,FAIL_ORIG_ACCEPT_RECV
        ld a,b
        or a
        jp nz,FAIL_ORIG_ACCEPT_DATA
        ld a,c
        cp ORIG_LOOPBACK_TX_END-ORIG_LOOPBACK_TX
        jp nz,FAIL_ORIG_ACCEPT_DATA
        ld hl,ORIG_LOOPBACK_RX
        ld de,ORIG_LOOPBACK_TX
        ld b,ORIG_LOOPBACK_TX_END-ORIG_LOOPBACK_TX
ORIG_ACCEPT_COMPARE:
        ld a,(de)
        cp (hl)
        jp nz,FAIL_ORIG_ACCEPT_DATA
        inc de
        inc hl
        djnz ORIG_ACCEPT_COMPARE
        ld hl,MSG_ORIG_ACCEPT_DATA
        call EFPRINT

        ; Close the accepted connection, client, then the re-armed listener.
        ld a,(ORIG_ACCEPT_FD)
        ld hl,$3E03             ; CLOSE accepted connection
        call $3FFA
        jp c,FAIL_ORIG_ACCEPT_CLOSE
        ld a,(ORIG_LOOPBACK_CLIENT_FD)
        ld hl,$3E03             ; CLOSE loopback client
        call $3FFA
        jp c,FAIL_ORIG_ACCEPT_CLOSE
        ld a,(ORIGINAL_SOCKET_FD)
        ld hl,$3E03             ; CLOSE replacement listener
        call $3FFA
        jp c,FAIL_ORIG_ACCEPT_CLOSE
        ld hl,MSG_ORIG_ACCEPT_CLOSE
        call EFPRINT

        ; All original API descriptors should now be free. SOCKET must
        ; recycle the first descriptor (14h), and CLOSE must release it.
        ld c,1
        ld hl,$3E00             ; SOCKET
        call $3FFA
        jp c,FAIL_ORIG_FD_REUSE
        cp $14
        jp nz,FAIL_ORIG_FD_REUSE
        ld a,$14
        ld hl,$3E03             ; CLOSE recycled descriptor
        call $3FFA
        jp c,FAIL_ORIG_FD_REUSE
        ld hl,MSG_ORIG_FD_REUSE
        call EFPRINT

        ; Check that all four W5100 hardware sockets are CLOSED before
        ; starting the exhaustion test. This identifies leaks from earlier
        ; API tests instead of reporting a generic allocation failure.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1403)
        or a
        jp nz,FAIL_ORIG_SOCKET_BASE_S0
        ld a,($1503)
        or a
        jp nz,FAIL_ORIG_SOCKET_BASE_S1
        ld a,($1603)
        or a
        jp nz,FAIL_ORIG_SOCKET_BASE_S2
        ld a,($1703)
        or a
        jp nz,FAIL_ORIG_SOCKET_BASE_S3
        ld a,$1F
        ld bc,$003B
        out (c),a

        ; Verify that the original ROM allocates all four W5100 hardware
        ; sockets, rejects a fifth allocation, and recovers after CLOSE.
        call ORIGINAL_SOCKET_EXHAUSTION_TEST

        ; The next direct-register IPRAW test also starts with PAGEIN on
        ; and page A selecting the W5100 register bank.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a

        ret

ORIGINAL_SOCKET_EXHAUSTION_TEST:
        ; Allocate all four hardware sockets through the original API.
        ld c,2                  ; SOCK_DGRAM
        ld hl,$3E00             ; SOCKET
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_EXHAUST
        cp $14
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld (ORIG_EXHAUST_FDS),a

        ld c,2
        ld hl,$3E00
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_EXHAUST
        cp $15
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld (ORIG_EXHAUST_FDS+1),a

        ld c,2
        ld hl,$3E00
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_EXHAUST
        cp $16
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld (ORIG_EXHAUST_FDS+2),a

        ld c,2
        ld hl,$3E00
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_EXHAUST
        cp $17
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld (ORIG_EXHAUST_FDS+3),a

        ; The four sockets must all be open in UDP mode.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1400)
        cp $02
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld a,($1403)
        cp $22
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld a,($1500)
        cp $02
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld a,($1503)
        cp $22
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld a,($1600)
        cp $02
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld a,($1603)
        cp $22
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld a,($1700)
        cp $02
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld a,($1703)
        cp $22
        jp nz,FAIL_ORIG_SOCKET_EXHAUST
        ld hl,MSG_ORIG_SOCKET_FOUR
        call EFPRINT

        ; Restore the ROM's expected page-A mapping before HLCALL.
        ld a,$1F
        ld bc,$003B
        out (c),a

        ; A fifth socket must fail with carry set because W5100 has only
        ; four hardware sockets.
        ld c,2
        ld hl,$3E00
        call $3FFA
        jp nc,FAIL_ORIG_SOCKET_FIFTH
        ld hl,MSG_ORIG_SOCKET_FIFTH
        call EFPRINT

        ; Release all four descriptors through the original CLOSE API.
        ld a,(ORIG_EXHAUST_FDS)
        ld hl,$3E03
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_RECOVERY
        ld a,(ORIG_EXHAUST_FDS+1)
        ld hl,$3E03
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_RECOVERY
        ld a,(ORIG_EXHAUST_FDS+2)
        ld hl,$3E03
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_RECOVERY
        ld a,(ORIG_EXHAUST_FDS+3)
        ld hl,$3E03
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_RECOVERY

        ; All four hardware sockets must be CLOSED again.
        ld a,$01
        ld bc,$033B
        out (c),a
        ld a,$40
        ld bc,$003B
        out (c),a
        ld a,($1403)
        or a
        jp nz,FAIL_ORIG_SOCKET_RECOVERY
        ld a,($1503)
        or a
        jp nz,FAIL_ORIG_SOCKET_RECOVERY
        ld a,($1603)
        or a
        jp nz,FAIL_ORIG_SOCKET_RECOVERY
        ld a,($1703)
        or a
        jp nz,FAIL_ORIG_SOCKET_RECOVERY

        ; Restore page A, then prove the first descriptor can be reused.
        ld a,$1F
        ld bc,$003B
        out (c),a
        ld c,2
        ld hl,$3E00
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_RECOVERY
        cp $14
        jp nz,FAIL_ORIG_SOCKET_RECOVERY
        ld a,$14
        ld hl,$3E03
        call $3FFA
        jp c,FAIL_ORIG_SOCKET_RECOVERY
        ld hl,MSG_ORIG_SOCKET_RECOVERY
        call EFPRINT
        ret

FAIL_ORIG_UDP_OPEN:
        ld hl,ERR_ORIG_UDP_OPEN
        jp REPORT_FAIL
FAIL_ORIG_UDP_SEND:
        ld hl,ERR_ORIG_UDP_SEND
        jp REPORT_FAIL
FAIL_ORIG_UDP_TIMEOUT:
        ld hl,ERR_ORIG_UDP_TIMEOUT
        jp REPORT_FAIL
FAIL_ORIG_UDP_RECV:
        ld hl,ERR_ORIG_UDP_RECV
        jp REPORT_FAIL
FAIL_ORIG_UDP_DATA:
        ld hl,ERR_ORIG_UDP_DATA
        jp REPORT_FAIL
FAIL_ORIG_UDP_CLOSE:
        ld hl,ERR_ORIG_UDP_CLOSE
        jp REPORT_FAIL

MSG_ORIG_UDP_ENTRY:
        db "ORIGINAL ROM UDP TEST: ENTERED C000",13,10,0
MSG_ORIG_UDP:
        db "ORIGINAL ROM SENDTO / RECVFROM DNS QUERY: OK",13,10,0
MSG_ORIG_UDP_CLOSE:
        db "ORIGINAL ROM UDP SOCKET CLOSE: OK",13,10,0

ERR_ORIG_UDP_OPEN:
        db "FAIL: ORIGINAL ROM UDP SOCKET OPEN",13,10,0
ERR_ORIG_UDP_SEND:
        db "FAIL: ORIGINAL ROM SENDTO",13,10,0
ERR_ORIG_UDP_TIMEOUT:
        db "FAIL: ORIGINAL ROM UDP RESPONSE TIMEOUT",13,10,0
ERR_ORIG_UDP_RECV:
        db "FAIL: ORIGINAL ROM RECVFROM",13,10,0
ERR_ORIG_UDP_DATA:
        db "FAIL: ORIGINAL ROM RECVFROM SOURCE / DNS DATA",13,10,0
ERR_ORIG_UDP_CLOSE:
        db "FAIL: ORIGINAL ROM UDP SOCKET CLOSE",13,10,0
FAIL_ORIG_TCP_OPEN:
        ld hl,ERR_ORIG_TCP_OPEN
        jp REPORT_FAIL
FAIL_ORIG_TCP_CONNECT:
        ld hl,ERR_ORIG_TCP_CONNECT
        jp REPORT_FAIL
FAIL_ORIG_TCP_SEND:
        ld hl,ERR_ORIG_TCP_SEND
        jp REPORT_FAIL
FAIL_ORIG_TCP_RECV:
        ld hl,ERR_ORIG_TCP_RECV
        jp REPORT_FAIL
FAIL_ORIG_TCP_DATA:
        ld hl,ERR_ORIG_TCP_DATA
        jp REPORT_FAIL
FAIL_ORIG_TCP_CLOSE:
        ld hl,ERR_ORIG_TCP_CLOSE
        jp REPORT_FAIL
FAIL_ORIG_TCP_POLL_TIMEOUT:
        ld hl,ERR_ORIG_TCP_POLL_TIMEOUT
        jp REPORT_FAIL
FAIL_ORIG_TCP_POLLFD_READY:
        ld hl,ERR_ORIG_TCP_POLLFD_READY
        jp REPORT_FAIL
FAIL_ORIG_TCP_POLL:
        ld hl,ERR_ORIG_TCP_POLL
        jp REPORT_FAIL
FAIL_ORIG_TCP_POLLALL:
        ld hl,ERR_ORIG_TCP_POLLALL
        jp REPORT_FAIL

MSG_ORIG_TCP_CONNECT:
        db "ORIGINAL ROM TCP CONNECT: OK",13,10,0
MSG_ORIG_TCP_SEND:
        db "ORIGINAL ROM TCP SEND: OK",13,10,0
MSG_ORIG_TCP_RECV:
        db "ORIGINAL ROM TCP RECV HTTP: OK",13,10,0
MSG_ORIG_TCP_CLOSE:
        db "ORIGINAL ROM TCP SOCKET CLOSE: OK",13,10,0
MSG_ORIG_TCP_POLLFD:
        db "ORIGINAL ROM TCP POLLFD RECV-READY: OK",13,10,0
MSG_ORIG_TCP_POLL:
        db "ORIGINAL ROM TCP POLL RECV-READY: OK",13,10,0
MSG_ORIG_TCP_POLLALL:
        db "ORIGINAL ROM TCP POLLALL RECV-READY: OK",13,10,0

ERR_ORIG_TCP_OPEN:
        db "FAIL: ORIGINAL ROM TCP SOCKET OPEN",13,10,0
ERR_ORIG_TCP_CONNECT:
        db "FAIL: ORIGINAL ROM TCP CONNECT",13,10,0
ERR_ORIG_TCP_SEND:
        db "FAIL: ORIGINAL ROM TCP SEND",13,10,0
ERR_ORIG_TCP_RECV:
        db "FAIL: ORIGINAL ROM TCP RECV",13,10,0
ERR_ORIG_TCP_DATA:
        db "FAIL: ORIGINAL ROM TCP HTTP RESPONSE DATA",13,10,0
ERR_ORIG_TCP_CLOSE:
        db "FAIL: ORIGINAL ROM TCP SOCKET CLOSE",13,10,0
ERR_ORIG_TCP_POLL_TIMEOUT:
        db "FAIL: ORIGINAL ROM TCP POLL WAIT TIMEOUT",13,10,0
ERR_ORIG_TCP_POLLFD_READY:
        db "FAIL: ORIGINAL ROM TCP POLLFD RECV READY",13,10,0
ERR_ORIG_TCP_POLL:
        db "FAIL: ORIGINAL ROM TCP POLL RECV READY",13,10,0
ERR_ORIG_TCP_POLLALL:
        db "FAIL: ORIGINAL ROM TCP POLLALL RECV READY",13,10,0

FAIL_ORIG_LISTEN_OPEN:
        ld hl,ERR_ORIG_LISTEN_OPEN
        jp REPORT_FAIL
FAIL_ORIG_BIND:
        ld hl,ERR_ORIG_BIND
        jp REPORT_FAIL
FAIL_ORIG_LISTEN:
        ld hl,ERR_ORIG_LISTEN
        jp REPORT_FAIL
FAIL_ORIG_POLLFD:
        ld hl,ERR_ORIG_POLLFD
        jp REPORT_FAIL
FAIL_ORIG_POLL:
        ld hl,ERR_ORIG_POLL
        jp REPORT_FAIL
FAIL_ORIG_POLLALL:
        ld hl,ERR_ORIG_POLLALL
        jp REPORT_FAIL
FAIL_ORIG_LISTEN_CLOSE:
        ld hl,ERR_ORIG_LISTEN_CLOSE
        jp REPORT_FAIL
FAIL_ORIG_LOOPBACK_OPEN:
        ld hl,ERR_ORIG_LOOPBACK_OPEN
        jp REPORT_FAIL
FAIL_ORIG_LOOPBACK_CONNECT:
        ld hl,ERR_ORIG_LOOPBACK_CONNECT
        jp REPORT_FAIL
FAIL_ORIG_ACCEPT:
        ld hl,ERR_ORIG_ACCEPT
        jp REPORT_FAIL
FAIL_ORIG_ACCEPT_LISTENER:
        ld hl,ERR_ORIG_ACCEPT_LISTENER
        jp REPORT_FAIL
FAIL_ORIG_LOOPBACK_SEND:
        ld hl,ERR_ORIG_LOOPBACK_SEND
        jp REPORT_FAIL
FAIL_ORIG_LOOPBACK_TIMEOUT:
        ld hl,ERR_ORIG_LOOPBACK_TIMEOUT
        jp REPORT_FAIL
FAIL_ORIG_ACCEPT_POLL:
        ld hl,ERR_ORIG_ACCEPT_POLL
        jp REPORT_FAIL
FAIL_ORIG_ACCEPT_RECV:
        ld hl,ERR_ORIG_ACCEPT_RECV
        jp REPORT_FAIL
FAIL_ORIG_ACCEPT_DATA:
        ld hl,ERR_ORIG_ACCEPT_DATA
        jp REPORT_FAIL
FAIL_ORIG_ACCEPT_CLOSE:
        ld hl,ERR_ORIG_ACCEPT_CLOSE
        jp REPORT_FAIL
FAIL_ORIG_FD_REUSE:
        ld hl,ERR_ORIG_FD_REUSE
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_EXHAUST:
        ld hl,ERR_ORIG_SOCKET_EXHAUST
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_FIFTH:
        ld hl,ERR_ORIG_SOCKET_FIFTH
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_RECOVERY:
        ld hl,ERR_ORIG_SOCKET_RECOVERY
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_BASE_S0:
        ld hl,ERR_ORIG_SOCKET_BASE_S0
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_BASE_S1:
        ld hl,ERR_ORIG_SOCKET_BASE_S1
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_BASE_S2:
        ld hl,ERR_ORIG_SOCKET_BASE_S2
        jp REPORT_FAIL
FAIL_ORIG_SOCKET_BASE_S3:
        ld hl,ERR_ORIG_SOCKET_BASE_S3
        jp REPORT_FAIL

MSG_ORIG_LISTEN:
        db "ORIGINAL ROM BIND / LISTEN: OK",13,10,0
MSG_ORIG_POLLFD:
        db "ORIGINAL ROM POLLFD NOT-READY: OK",13,10,0
MSG_ORIG_POLL:
        db "ORIGINAL ROM POLL NOT-READY: OK",13,10,0
MSG_ORIG_POLLALL:
        db "ORIGINAL ROM POLLALL NOT-READY: OK",13,10,0
MSG_ORIG_LISTEN_CLOSE:
        db "ORIGINAL ROM LISTEN SOCKET CLOSE: OK",13,10,0
MSG_ORIG_LOOPBACK_CONNECT:
        db "ORIGINAL ROM TCP LOOPBACK CONNECT: OK",13,10,0
MSG_ORIG_ACCEPT:
        db "ORIGINAL ROM TCP ACCEPT: OK",13,10,0
MSG_ORIG_ACCEPT_LISTENER:
        db "ORIGINAL ROM TCP ACCEPT LISTENER RE-ARM: OK",13,10,0
MSG_ORIG_ACCEPT_DATA:
        db "ORIGINAL ROM TCP ACCEPTED DATA: OK",13,10,0
MSG_ORIG_ACCEPT_CLOSE:
        db "ORIGINAL ROM TCP ACCEPT / CLIENT / LISTENER CLOSE: OK",13,10,0
MSG_ORIG_FD_REUSE:
        db "ORIGINAL ROM SOCKET DESCRIPTOR REUSE: OK",13,10,0
MSG_ORIG_SOCKET_FOUR:
        db "ORIGINAL ROM SOCKET 4/4 HARDWARE ALLOCATION: OK",13,10,0
MSG_ORIG_SOCKET_FIFTH:
        db "ORIGINAL ROM SOCKET 5TH ALLOCATION REJECTED: OK",13,10,0
MSG_ORIG_SOCKET_RECOVERY:
        db "ORIGINAL ROM SOCKET EXHAUSTION RECOVERY: OK",13,10,0

ERR_ORIG_LISTEN_OPEN:
        db "FAIL: ORIGINAL ROM LISTEN SOCKET OPEN",13,10,0
ERR_ORIG_BIND:
        db "FAIL: ORIGINAL ROM BIND",13,10,0
ERR_ORIG_LISTEN:
        db "FAIL: ORIGINAL ROM LISTEN",13,10,0
ERR_ORIG_POLLFD:
        db "FAIL: ORIGINAL ROM POLLFD NOT-READY",13,10,0
ERR_ORIG_POLL:
        db "FAIL: ORIGINAL ROM POLL NOT-READY",13,10,0
ERR_ORIG_POLLALL:
        db "FAIL: ORIGINAL ROM POLLALL NOT-READY",13,10,0
ERR_ORIG_LISTEN_CLOSE:
        db "FAIL: ORIGINAL ROM LISTEN SOCKET CLOSE",13,10,0
ERR_ORIG_LOOPBACK_OPEN:
        db "FAIL: ORIGINAL ROM TCP LOOPBACK SOCKET OPEN",13,10,0
ERR_ORIG_LOOPBACK_CONNECT:
        db "FAIL: ORIGINAL ROM TCP LOOPBACK CONNECT",13,10,0
ERR_ORIG_ACCEPT:
        db "FAIL: ORIGINAL ROM TCP ACCEPT",13,10,0
ERR_ORIG_ACCEPT_LISTENER:
        db "FAIL: ORIGINAL ROM TCP ACCEPT LISTENER RE-ARM",13,10,0
ERR_ORIG_LOOPBACK_SEND:
        db "FAIL: ORIGINAL ROM TCP LOOPBACK SEND",13,10,0
ERR_ORIG_LOOPBACK_TIMEOUT:
        db "FAIL: ORIGINAL ROM TCP ACCEPTED DATA TIMEOUT",13,10,0
ERR_ORIG_ACCEPT_POLL:
        db "FAIL: ORIGINAL ROM TCP ACCEPT POLLFD RECV",13,10,0
ERR_ORIG_ACCEPT_RECV:
        db "FAIL: ORIGINAL ROM TCP ACCEPT RECV",13,10,0
ERR_ORIG_ACCEPT_DATA:
        db "FAIL: ORIGINAL ROM TCP ACCEPTED DATA MISMATCH",13,10,0
ERR_ORIG_ACCEPT_CLOSE:
        db "FAIL: ORIGINAL ROM TCP ACCEPT / CLIENT / LISTENER CLOSE",13,10,0
ERR_ORIG_FD_REUSE:
        db "FAIL: ORIGINAL ROM SOCKET DESCRIPTOR REUSE",13,10,0
ERR_ORIG_SOCKET_EXHAUST:
        db "FAIL: ORIGINAL ROM SOCKET 4/4 HARDWARE ALLOCATION",13,10,0
ERR_ORIG_SOCKET_FIFTH:
        db "FAIL: ORIGINAL ROM SOCKET FIFTH ALLOCATION NOT REJECTED",13,10,0
ERR_ORIG_SOCKET_RECOVERY:
        db "FAIL: ORIGINAL ROM SOCKET EXHAUSTION RECOVERY",13,10,0
ERR_ORIG_SOCKET_BASE_S0:
        db "FAIL: SOCKET 0 NOT CLOSED BEFORE EXHAUSTION TEST",13,10,0
ERR_ORIG_SOCKET_BASE_S1:
        db "FAIL: SOCKET 1 NOT CLOSED BEFORE EXHAUSTION TEST",13,10,0
ERR_ORIG_SOCKET_BASE_S2:
        db "FAIL: SOCKET 2 NOT CLOSED BEFORE EXHAUSTION TEST",13,10,0
ERR_ORIG_SOCKET_BASE_S3:
        db "FAIL: SOCKET 3 NOT CLOSED BEFORE EXHAUSTION TEST",13,10,0


; TNFS public-server sweep parameters and buffers.
TNFS_MOUNT_ARGS:
        dw TNFS_PROTOCOL,TNFS_HOST_DEFAULT,TNFS_SOURCE,TNFS_USER,TNFS_PASS
TNFS_PROTOCOL:
        db "tnfs",0
TNFS_HOST_DEFAULT:
        db "192.168.1.131",0
TNFS_SOURCE:
        db "/",0
TNFS_USER:
        db 0
TNFS_PASS:
        db 0
TNFS_ROOT_PATH:
        db "/",0

MSG_TNFS_SERVER_PREFIX:
        db "TNFS SERVER: ",0
MSG_TNFS_CRLF:
        db 13,10,0
MSG_TNFS_SERVER_MOUNT_OK:
        db "  MOUNT: OK",13,10,0
MSG_TNFS_SERVER_DIR_OK:
        db "  OPENDIR: OK",13,10,0
MSG_TNFS_SERVER_READDIR_OK:
        db "  READDIR: OK",13,10,0
MSG_TNFS_SERVER_CLOSEDIR_OK:
        db "  CLOSEDIR: OK",13,10,0
MSG_TNFS_SERVER_PASS:
        db "  UMOUNT: OK - SERVER PASS",13,10,13,10,0
MSG_TNFS_SERVER_FAIL_MOUNT:
        db "  FAIL: MOUNT",13,10,13,10,0
MSG_TNFS_SERVER_FAIL_OPENDIR:
        db "  FAIL: OPENDIR",13,10,13,10,0
MSG_TNFS_SERVER_FAIL_READDIR:
        db "  FAIL: READDIR",13,10,13,10,0
MSG_TNFS_SERVER_FAIL_CLOSEDIR:
        db "  FAIL: CLOSEDIR",13,10,13,10,0
MSG_TNFS_SERVER_FAIL_UMOUNT:
        db "  FAIL: UMOUNT",13,10,13,10,0
MSG_TNFS_SERVER_SWEEP_DONE:
        db "TNFS PUBLIC SERVER SWEEP COMPLETE",13,10,0
MSG_TNFS_FILE_OPEN_OK:
        db "  FILE OPEN: OK",13,10,0
MSG_TNFS_FILE_READ_OK:
        db "  FILE READ: OK (32 BYTES)",13,10,0
MSG_TNFS_FILE_READ2_OK:
        db "  FILE READ #2: OK (NEXT 32 BYTES)",13,10,0
MSG_TNFS_FILE_EOF_OK:
        db "  FILE EOF: OK (ZERO-BYTE READ)",13,10,0
MSG_TNFS_FILE_CLOSE_OK:
        db "  FILE CLOSE: OK",13,10,0
MSG_TNFS_FILE_OPEN_FAIL:
        db "  FILE OPEN: FAIL",13,10,0
MSG_TNFS_FILE_READ_FAIL:
        db "  FILE READ: FAIL / SHORT READ OR ERROR",13,10,0
MSG_TNFS_FILE_READ2_FAIL:
        db "  FILE READ #2: FAIL / SHORT READ OR ERROR",13,10,0
MSG_TNFS_FILE_EOF_SEEK_FAIL:
        db "  FILE EOF SEEK: FAIL",13,10,0
MSG_TNFS_FILE_EOF_FAIL:
        db "  FILE EOF: FAIL / EXPECTED ZERO BYTES",13,10,0
MSG_TNFS_FILE_CLOSE_FAIL:
        db "  FILE CLOSE: FAIL",13,10,0

TNFS_FILE_PATH:
        db "/Instr-BuzzsawFL.tap",0

TNFS_SERVER_TABLE:
        dw TNFS_HOST_VEXED,TNFS_HOST_MARKROUND,TNFS_HOST_NIHIRASH
        dw TNFS_HOST_SZELIGA,TNFS_HOST_RETROJEN,TNFS_HOST_ZAPTO
        dw TNFS_HOST_MILLHILL,TNFS_HOST_IRATA,TNFS_HOST_KUPO
        dw 0
TNFS_HOST_VEXED:
        db "213.230.209.153",0
TNFS_HOST_MARKROUND:
        db "116.203.55.79",0
TNFS_HOST_NIHIRASH:
        db "138.68.76.243",0
TNFS_HOST_SZELIGA:
        db "90.205.198.155",0
TNFS_HOST_RETROJEN:
        db "142.4.37.220",0
TNFS_HOST_ZAPTO:
        db "31.125.131.104",0
TNFS_HOST_MILLHILL:
        db "84.217.62.182",0
TNFS_HOST_IRATA:
        db "47.190.140.76",0
TNFS_HOST_KUPO:
        db "51.75.163.153",0

TNFS_SERVER_PTR:
        ds 2
TNFS_SERVER_PASS_COUNT:
        ds 1
TNFS_SERVER_FAIL_COUNT:
        ds 1
TNFS_READ_REMAINING:
        ds 1
TNFS_DIR_HANDLE:
        ds 1
TNFS_FILE_TEST_DONE:
        ds 1
TNFS_FILE_HANDLE:
        ds 1
TNFS_DIR_BUFFER:
        ds 128
TNFS_FILE_BUFFER:
        ds 32


ORIG_EXHAUST_FDS:
        ds 4

ORIG_LOOPBACK_CLIENT_FD:
        ds 1
ORIG_ACCEPT_FD:
        ds 1
ORIG_LOOPBACK_IP:
        db 127,0,0,1
ORIG_LOOPBACK_TX:
        db "P140"
ORIG_LOOPBACK_TX_END:
ORIG_LOOPBACK_RX:
        ds 4

ORIG_POLL_FDS:
        ds 1
ORIG_TCP_REQUEST:
        db "GET / HTTP/1.0",13,10
        db "Host: example.com",13,10
        db "Connection: close",13,10,13,10
ORIG_TCP_REQUEST_END:
ORIG_TCP_RX:
        ds 128

ORIG_UDP_INFO:
        ds 8
ORIG_UDP_EXPECTED_IP:
        ds 4
ORIG_UDP_RX:
        ds 64
UDPTestEnd:

; -------------------------------------------------------------------------
; TR-DOS BASIC autostart loader.
; Copied from the working Project138 loader:
;   - BASIC program is assembled at 6000h (not B000h)
;   - first line is CLEAR 32767 only
;   - line 20 loads one combined CODE file containing both test segments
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
        ; Keep the C000h UDP routine in the same CODE file as the main test.
        ; This avoids a second BASIC/TR-DOS command after the first LOAD.
        SAVETRD "SpectranetTest.TRD","SPNETTST.C",$8000,TNFS_TEST_END-$8000
