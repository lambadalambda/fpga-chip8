# Tang Nano 20K (3921) hardware notes

This repo targets the Sipeed Tang Nano 20K (GW2AR-LV18QN88C8/I7).

Reference schematic:
- `docs/hardware/Tang_Nano_20K_3921_Schematics.pdf`

## microSD wiring (SPI mode)

The board routes the microSD socket to FPGA pins labeled as SDIO signals. We can still use the card in **SPI mode** (simpler than full SDIO).

From the schematic (sheet “PERIPHERALS”, “MICRO SD CARD” block):

- `SCK`  → `PIN83_SDIO_CLK`  (SD `CLK`)
- `MOSI` → `PIN82_SDIO_CMD`  (SD `CMD`)
- `MISO` → `PIN84_SDIO_D0`   (SD `DAT0`)
- `CS`   → `PIN81_SDIO_D3`   (SD `DAT3/CD`)

Notes:
- There are 10k pull-ups to 3V3 on the SD lines (as expected).
- `PIN80_SDIO_D2` and `PIN85_SDIO_D1` are present but not required for SPI mode.

