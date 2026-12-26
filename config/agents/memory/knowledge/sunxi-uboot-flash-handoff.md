## TL;DR
Sunxi U-Boot 2018.07 (A523/P30T) chooses NAND vs MMC in sunxi_flash_init from two boot0-written globals at U-Boot base+0xe0 (workmode) and +0xe4 (storage_type); DTB nand0 status="disabled" does NOT gate it. Setting storage_type=2 (card2/eMMC) makes U-Boot skip raw NAND init entirely; setting workmode=18 makes sunxi_flash_init return 0 with no storage init but forces a USB-debug bootcmd.

## Evidence
- Disassembly at pre-reloc 0x4a0509d0: 0x4a0029f8 reads global+0xe0 -> r4 (workmode), 0x4a002a18 reads global+0xe4 -> r6 (storage_type); printf "workmode = %d,storage type = %d"; dispatch on r4: 18 -> immediate return 0; 0/19 -> switch on r6 where 0 -> NAND ops (0x4a0507e0), 1/2/4 -> MMC ops (0x4a0507f4).
- Literals 0x4a002a00/0x4a002a28 = 0x4a000000 (U-Boot link base); globals are inside the relocated image.
- Stock sunxi.fex DTB already has /soc@3000000/nand0@4011000 status="disabled" and boot_devices=sdmmc, yet U-Boot still ran NAND_UbootInit when storage_type=0.
- Host-side proof: loader writes 2 to 0x4a0000e4 after copying U-Boot, before jump -> log shows "workmode = 0,storage type = 2" then [mmc] init; zero NAND_UbootInit lines.
- Workmode=18 additionally reached "Loading Environment from SUNXI_FLASH... OK", "Hit any key to stop autoboot", then hung in "run usb debug" bootcmd.
- MMC path with storage_type=2: crafted 512-byte info region at eMMC LBA 0x5fb8 (magic 'acmm' 0x6d6d6361 at +0x14, checksum at +0x18, length at +0x1c) clears "region magic is not right"; remaining blocker is "Write pattern failed" in tuning (write pattern to buffer, not card CMD24/25).
