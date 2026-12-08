Project140 Spectranet TNFS test share

This directory is exported by Run-Spectranet-TNFS-Server.bat.
Mount the share using the host IPv4 address and UDP port 16384.
The test server implements MOUNT, UMOUNT, OPENDIR, READDIR, CLOSEDIR,
read-only OPEN, READ and CLOSE.
The guest smoke test checks the SAMPLE.TXT directory entry and reads
and verifies the first 25 bytes of that file through the original TNFS ROM.
