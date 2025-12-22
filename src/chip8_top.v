module chip8_top(
  input clk,
  input reset,
  input [15:0] key_state,
  input vblank,
  output key_wait,
  output [3:0] key_wait_reg
);

  wire [11:0] mem_addr;
  wire [7:0] mem_read;
  wire [7:0] mem_write;
  wire mem_we;
  wire disp_clear;
  wire disp_scroll_we;
  wire [1:0] disp_scroll_dir;
  wire [3:0] disp_scroll_n;
  wire disp_draw_we;
  wire [6:0] disp_draw_x;
  wire [5:0] disp_draw_y;
  wire [7:0] disp_draw_byte;
  wire disp_draw_collision;
  wire disp_busy;
  wire disp_hires;

  cpu u_cpu(
    .clk(clk),
    .reset(reset),
    .key_state(key_state),
    .vblank(vblank),
    .mem_read(mem_read),
    .mem_addr(mem_addr),
    .mem_we(mem_we),
    .mem_write(mem_write),
    .disp_clear(disp_clear),
    .disp_scroll_we(disp_scroll_we),
    .disp_scroll_dir(disp_scroll_dir),
    .disp_scroll_n(disp_scroll_n),
    .disp_draw_we(disp_draw_we),
    .disp_draw_x(disp_draw_x),
    .disp_draw_y(disp_draw_y),
    .disp_draw_byte(disp_draw_byte),
    .disp_draw_collision(disp_draw_collision),
    .disp_busy(disp_busy),
    .disp_hires(disp_hires),
    .key_wait(key_wait),
    .key_wait_reg(key_wait_reg)
  );

  chip8_memory u_mem (
    .clk(clk),
    .addr(mem_addr),
    .dout(mem_read),
    .we(mem_we),
    .din(mem_write)
  );

  chip8_display u_display (
    .clk(clk),
    .clear(disp_clear),
    .hires(disp_hires),
    .scroll_we(disp_scroll_we),
    .scroll_dir(disp_scroll_dir),
    .scroll_n(disp_scroll_n),
    .draw_we(disp_draw_we),
    .draw_x(disp_draw_x),
    .draw_y(disp_draw_y),
    .draw_byte(disp_draw_byte),
    .draw_collision(disp_draw_collision),
    .busy(disp_busy),
    .read_x(7'd0),
    .read_y(6'd0),
    .read_pixel()
  );

`ifdef WITH_SOC
  wire soc_trap;
  wire [31:0] soc_mmio_reg;
  wire [15:0] soc_ui_read_data;
  wire soc_dbg_mmio_write_seen;
  wire soc_dbg_ui_write_seen;
  wire soc_dbg_ifetch0_seen;
  wire [31:0] soc_dbg_ifetch0_data;
  wire soc_dbg_ifetch1_seen;
  wire [31:0] soc_dbg_ifetch1_data;
  wire soc_dbg_ifetch2_seen;
  wire [31:0] soc_dbg_ifetch2_data;
  wire soc_dbg_ifetch3_seen;
  wire [31:0] soc_dbg_ifetch3_data;

  picorv32_soc u_soc (
    .clk(clk),
    .resetn(~reset),
    .buttons(2'b00),
    .sd_miso(1'b1),
    .sd_cs_n(),
    .sd_clk(),
    .sd_mosi(),
    .trap(soc_trap),
    .mmio_reg(soc_mmio_reg),
    .chip8_mem_we(),
    .chip8_mem_addr(),
    .chip8_mem_write(),
    .ui_read_addr(12'd0),
    .ui_read_data(soc_ui_read_data),
    .dbg_mmio_write_seen(soc_dbg_mmio_write_seen),
    .dbg_ui_write_seen(soc_dbg_ui_write_seen),
    .dbg_ifetch0_seen(soc_dbg_ifetch0_seen),
    .dbg_ifetch0_data(soc_dbg_ifetch0_data),
    .dbg_ifetch1_seen(soc_dbg_ifetch1_seen),
    .dbg_ifetch1_data(soc_dbg_ifetch1_data),
    .dbg_ifetch2_seen(soc_dbg_ifetch2_seen),
    .dbg_ifetch2_data(soc_dbg_ifetch2_data),
    .dbg_ifetch3_seen(soc_dbg_ifetch3_seen),
    .dbg_ifetch3_data(soc_dbg_ifetch3_data)
  );
`endif

endmodule
