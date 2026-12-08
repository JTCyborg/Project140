; ROM-resident HTTP/1.0 text viewer. Run %browse from the prompt.
; Code/strings are in Flash ROM; writable data uses a reserved SRAM page.
.include "spectranet.inc"
DNS_RESULT equ 0x1000
HTTP_RX equ 0x1100
TEXT_BUFFER equ 0x1300
RX_LENGTH equ 0x1400
SOCKET_FD equ 0x1402
HEADER_STATE equ 0x1403
IN_TAG equ 0x1404

.text
.globl F_init
.globl F_browse
F_init:
        ld hl,PARSETABLE
        ld b,1
        call ADDBASICEXT
        ret

.data
PARSETABLE:
        defb 0x0B
        defw CMD_BROWSE
        defb 0xFF
        defw F_browse
CMD_BROWSE:
        defb "%browse",0

.text
F_browse:
        call STATEMENT_END
        jp HTTP_MAIN

HTTP_MAIN:
        ld hl,MSG_TITLE
        call PRINT_STRING

        ; Seed the original ROM resolver while page A still exposes W5100.
        ld a,1
        ld bc,0x033B
        out (c),a
        ld a,0x40
        ld bc,0x003B
        out (c),a
        ld a,($1001)
        ld ($3F39),a
        ld a,($1002)
        ld ($3F3A),a
        ld a,($1003)
        ld ($3F3B),a
        ld a,($1004)
        ld ($3F3C),a

        ; Preserve the W5100 page-A mapping and reserve writable SRAM.
        ld hl,0x3E81             ; PUSHPAGEA
        call 0x3FFA
        ld a,0xFC
        ld hl,0x3E9F             ; RESERVEPAGE
        call 0x3FFA
        jp c,ERR_NO_RAM
        push af
        ld hl,0x3E33             ; SETPAGEA
        call 0x3FFA
        pop af
        push af                  ; page id, released in HTTP_CLEAN_EXIT
        ld a,0xFF
        ld (SOCKET_FD),a

        ld hl,HOST_NAME
        ld de,DNS_RESULT
        ld ix,0x3E27             ; GETHOSTBYNAME
        call 0x3FFD
        jp c,ERR_DNS
        or a
        jp nz,ERR_DNS

        ld c,1                   ; SOCK_STREAM
        ld hl,0x3E00             ; SOCKET
        call 0x3FFA
        jp c,ERR_SOCKET
        cp 0x14
        jp nz,ERR_SOCKET
        ld (SOCKET_FD),a

        ld a,(SOCKET_FD)
        ld de,DNS_RESULT
        ld bc,80
        ld hl,0x3E0F             ; CONNECT
        call 0x3FFA
        jp c,ERR_CONNECT
        or a
        jp nz,ERR_CONNECT

        ld a,(SOCKET_FD)
        ld de,HTTP_REQUEST
        ld bc,HTTP_REQUEST_END-HTTP_REQUEST
        ld hl,0x3E12             ; SEND
        call 0x3FFA
        jp c,ERR_SEND
        ld hl,HTTP_REQUEST_END-HTTP_REQUEST
        or a
        sbc hl,bc
        jp nz,ERR_SEND

        ld a,(SOCKET_FD)
        ld de,HTTP_RX
        ld bc,512
        ld hl,0x3E15             ; RECV
        call 0x3FFA
        jp c,ERR_RECV
        ld (RX_LENGTH),bc
        ld a,b
        or c
        jp z,ERR_RECV

        ld a,(SOCKET_FD)
        ld hl,0x3E03             ; CLOSE
        call 0x3FFA
        ld a,0xFF
        ld (SOCKET_FD),a

        ; Locate CR LF CR LF separating headers and body.
        ld hl,HTTP_RX
        ld bc,(RX_LENGTH)
        xor a
        ld (HEADER_STATE),a
HEADER_SCAN:
        ld a,b
        or c
        jp z,ERR_HEADER
        ld a,(hl)
        inc hl
        dec bc
        ld d,a
        ld a,(HEADER_STATE)
        or a
        jp nz,HEADER_S1
        ld a,d
        cp 13
        jp nz,HEADER_SCAN
        ld a,1
        ld (HEADER_STATE),a
        jp HEADER_SCAN
HEADER_S1:
        cp 1
        jp nz,HEADER_S2
        ld a,d
        cp 10
        jp nz,HEADER_RESTART
        ld a,2
        ld (HEADER_STATE),a
        jp HEADER_SCAN
HEADER_S2:
        cp 2
        jp nz,HEADER_S3
        ld a,d
        cp 13
        jp nz,HEADER_RESTART
        ld a,3
        ld (HEADER_STATE),a
        jp HEADER_SCAN
HEADER_S3:
        ld a,d
        cp 10
        jp z,HEADER_FOUND
HEADER_RESTART:
        xor a
        ld (HEADER_STATE),a
        ld a,d
        cp 13
        jp nz,HEADER_SCAN
        ld a,1
        ld (HEADER_STATE),a
        jp HEADER_SCAN

; HL = body, BC = received body length. Strip tags; print visible text.
HEADER_FOUND:
        ld de,TEXT_BUFFER
        xor a
        ld (IN_TAG),a
TEXT_SCAN:
        ld a,b
        or c
        jp z,TEXT_DONE
        ld a,(hl)
        inc hl
        dec bc
        ld d,a
        cp '<'
        jp nz,TEXT_NOT_LT
        ld a,1
        ld (IN_TAG),a
        jp TEXT_SCAN
TEXT_NOT_LT:
        ld a,d
        cp '>'
        jp nz,TEXT_NOT_GT
        xor a
        ld (IN_TAG),a
        jp TEXT_SCAN
TEXT_NOT_GT:
        ld a,(IN_TAG)
        or a
        jp nz,TEXT_SCAN
        ld a,d
        cp 32
        jp c,TEXT_SCAN
        ld (de),a
        inc de
        jp TEXT_SCAN
TEXT_DONE:
        xor a
        ld (de),a
        ld hl,MSG_BODY
        call PRINT_STRING
        ld hl,TEXT_BUFFER
        call PRINT_STRING
        jp HTTP_CLEAN_EXIT

PRINT_STRING:
        push hl
        ld ix,0x3E2D             ; PRINT42
        call 0x3FFD
        pop hl
        ret

ERR_NO_RAM:
        ld hl,0x3E84             ; undo PUSHPAGEA
        call 0x3FFA
        ld hl,MSG_NO_RAM
        call PRINT_STRING
        jp EXIT_SUCCESS
ERR_DNS:
        ld hl,MSG_DNS
        jp SHOW_ERROR
ERR_SOCKET:
        ld hl,MSG_SOCKET
        jp SHOW_ERROR
ERR_CONNECT:
        ld hl,MSG_CONNECT
        jp SHOW_ERROR
ERR_SEND:
        ld hl,MSG_SEND
        jp SHOW_ERROR
ERR_RECV:
        ld hl,MSG_RECV
        jp SHOW_ERROR
ERR_HEADER:
        ld hl,MSG_HEADER
        jp SHOW_ERROR
SHOW_ERROR:
        push hl
        ld a,(SOCKET_FD)
        cp 0xFF
        jr z,SHOW_ERROR_PRINT
        ld hl,0x3E03
        call 0x3FFA
SHOW_ERROR_PRINT:
        pop hl
        call PRINT_STRING
        jp HTTP_CLEAN_EXIT

HTTP_CLEAN_EXIT:
        ld hl,0x3E84             ; POPPAGEA
        call 0x3FFA
        pop af
        ld hl,0x3EA2             ; FREEPAGE
        call 0x3FFA
        jp EXIT_SUCCESS

.data
HOST_NAME:
        defb "example.com",0
HTTP_REQUEST:
        defb "GET / HTTP/1.0",13,10
        defb "Host: example.com",13,10
        defb "Connection: close",13,10,13,10
HTTP_REQUEST_END:
MSG_TITLE:
        defb "PROJECT140 ROM HTTP VIEWER",13,10
        defb "GET http://example.com/",13,10,13,10,0
MSG_BODY:
        defb 13,10,"--- HTML TEXT (MAX 512 RESPONSE BYTES) ---",13,10,0
MSG_NO_RAM:
        defb "HTTP VIEWER: NO FREE SRAM PAGE",13,10,0
MSG_DNS:
        defb "HTTP VIEWER: DNS FAILED",13,10,0
MSG_SOCKET:
        defb "HTTP VIEWER: SOCKET FAILED",13,10,0
MSG_CONNECT:
        defb "HTTP VIEWER: TCP CONNECT FAILED",13,10,0
MSG_SEND:
        defb "HTTP VIEWER: SEND FAILED",13,10,0
MSG_RECV:
        defb "HTTP VIEWER: RECEIVE FAILED",13,10,0
MSG_HEADER:
        defb "HTTP VIEWER: HEADER NOT FOUND IN FIRST 512 BYTES",13,10,0
